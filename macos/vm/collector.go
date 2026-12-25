package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"syscall"
	"time"
)

var cidFile = regexp.MustCompile("^cid-[A-Z2-7]{26,}$")

func stateDir() (string, error) {
	root, err := os.UserCacheDir()
	if err != nil {
		return "", err
	}
	dir := filepath.Join(root, "ncecil.cooktop")
	if info, err := os.Lstat(dir); err == nil {
		if !info.IsDir() || info.Mode().Perm()&0077 != 0 || int(info.Sys().(*syscall.Stat_t).Uid) != os.Getuid() {
			return "", errors.New("expected a private Cooktop directory")
		}
	} else if !os.IsNotExist(err) {
		return "", err
	}
	return dir, nil
}

// A private socket accepts launch registrations only. The HTTP listener
// accepts OTLP metrics on issued paths and has no Docker or discovery API.
func (r *receiver) accept(ctx context.Context, socket net.Listener, dir, url string) {
	api := dockerHTTP(dockerSocket())
	slots := make(chan struct{}, maxClients)
	for {
		conn, err := socket.Accept()
		if err != nil {
			return
		}
		func() {
			defer conn.Close()
			conn.SetDeadline(time.Now().Add(100 * time.Millisecond))
			var c client
			if json.NewDecoder(io.LimitReader(conn, 512)).Decode(&c) != nil ||
				!marker.MatchString(c.Owner) || !c.alive() {
				return
			}
			switch c.Kind {
			case "dagger":
				path := metricsPath + rand.Text()
				r.Lock()
				defer r.Unlock()
				if len(r.clients) >= maxClients {
					return
				}
				r.clients[path] = c
				json.NewEncoder(conn).Encode(url + path)
			case "docker":
				select {
				case slots <- struct{}{}:
					path := filepath.Join(dir, "cid-"+rand.Text())
					if json.NewEncoder(conn).Encode(path) != nil {
						<-slots
						return
					}
					go func() {
						defer func() { <-slots }()
						r.meter.follow(ctx, api, c, path)
					}()
				default:
					return
				}
			}
		}()
	}
}

func (r *receiver) reap() int {
	r.Lock()
	defer r.Unlock()
	for path, c := range r.clients {
		if !c.alive() {
			delete(r.clients, path)
		}
	}
	return len(r.clients)
}

// The exporter URL is fixed at exec time. On exit forget all counters and
// session IDs. Acknowledge (and discard) final exports until the attached
// processes exit so quitting Cooktop doesn't write warnings to their stderr.
func (r *receiver) discard() {
	r.Lock()
	for path, c := range r.clients {
		r.clients[path] = client{PID: c.PID}
	}
	r.Unlock()
	r.meter.Lock()
	r.meter.jobs = nil
	r.meter.Unlock()
}

func collect() error {
	dir, err := stateDir()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	lock, err := os.Open(dir)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return err
	}
	// Clean leftovers only after acquiring the single-collector lock.
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if cidFile.MatchString(e.Name()) && e.Type().IsRegular() {
			os.Remove(filepath.Join(dir, e.Name()))
		}
	}
	socket := filepath.Join(dir, "launch.sock")
	os.Remove(socket)
	local, err := net.Listen("unix", socket)
	if err != nil {
		return err
	}
	defer local.Close()
	httpSocket, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	defer httpSocket.Close()
	m := &meter{jobs: make(map[string]*usage)}
	routes := &receiver{clients: make(map[string]client), meter: m, capacity: make(chan struct{}, 4)}
	server := http.Server{Handler: routes, ReadTimeout: 4 * time.Second, WriteTimeout: 4 * time.Second,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 16384}
	defer server.Close()
	go server.Serve(httpSocket)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan struct{})
	go func() {
		defer close(done)
		routes.accept(ctx, local, dir, "http://"+httpSocket.Addr().String())
	}()

	signal.Ignore(syscall.SIGPIPE)
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, os.Interrupt)
	defer signal.Stop(stop)
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	out := json.NewEncoder(os.Stdout)
collecting:
	for out.Encode(m.snapshot(time.Now())) == nil {
		select {
		case <-stop:
			break collecting
		case <-tick.C:
			routes.reap()
		}
	}
	cancel()
	local.Close()
	<-done
	routes.discard()
	lock.Close() // a new collector can start immediately
	os.Stdout.Close()
	for routes.reap() > 0 {
		select {
		case <-stop:
			return nil
		case <-tick.C:
		}
	}
	return nil
}
