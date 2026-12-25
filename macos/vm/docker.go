package main

import (
	"context"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

const dockerTask = "Docker container"

var containerID = regexp.MustCompile("^[a-f0-9]{64}$")

func dockerSocket() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".docker/run/docker.sock")
}

func dockerHTTP(socket string) *http.Client {
	return &http.Client{
		Timeout:       1500 * time.Millisecond,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				return (&net.Dialer{}).DialContext(ctx, "unix", socket)
			},
			MaxIdleConnsPerHost: 4, IdleConnTimeout: 10 * time.Second,
		},
	}
}

type stats struct {
	ID   string
	Read time.Time
	CPU  struct {
		Usage struct {
			Total *int64 `json:"total_usage"`
		} `json:"cpu_usage"`
	} `json:"cpu_stats"`
	Memory struct{ Usage *int64 } `json:"memory_stats"`
}

type pollResult int

const (
	retry pollResult = iota
	sampled
	stopped
)

// Poll only the ID returned by the exact docker run invocation, never list
// containers, inspect environments or use the name of a shared service.
func (m *meter) poll(api *http.Client, owner, id string) pollResult {
	if !containerID.MatchString(id) {
		return stopped
	}
	resp, err := api.Get("http://localhost/v1.41/containers/" + id + "/stats?stream=false&one-shot=true")
	if err != nil {
		return retry
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusConflict {
		return stopped
	}
	if resp.StatusCode != http.StatusOK {
		return retry
	}
	var s stats
	if json.NewDecoder(io.LimitReader(resp.Body, maxBody)).Decode(&s) != nil || s.Read.IsZero() {
		return retry
	}
	// Docker Desktop can omit id on a populated single-container response.
	if s.ID != "" && s.ID != id {
		return stopped
	}
	now := time.Now()
	cpu, memory := s.CPU.Usage.Total, s.Memory.Usage
	if now.Sub(s.Read) > stale || s.Read.After(now.Add(2*time.Second)) ||
		((cpu == nil || *cpu <= 0) && (memory == nil || *memory <= 0)) {
		return retry
	}
	if cpu != nil && *cpu >= 0 {
		m.record(id, owner, dockerTask, true, point{s.Read, *cpu / 1000}, now)
	}
	if memory != nil {
		m.record(id, owner, dockerTask, false, point{s.Read, *memory}, now)
	}
	return sampled
}

func (m *meter) follow(ctx context.Context, api *http.Client, c client, path string) {
	defer os.Remove(path)
	var id string
	for start := time.Now(); time.Since(start) < 30*time.Minute; time.Sleep(250 * time.Millisecond) {
		if ctx.Err() != nil {
			return
		}
		if f, err := os.Open(path); err == nil {
			data, _ := io.ReadAll(io.LimitReader(f, 66))
			f.Close()
			id = strings.TrimSpace(string(data))
			if containerID.MatchString(id) {
				break
			}
		}
		if !c.alive() {
			return
		}
	}
	if !containerID.MatchString(id) {
		return
	}
	os.Remove(path)
	// Detached containers can outlive their CLI. Bound retries if Docker
	// Desktop shuts down or only returns empty stats for a stopped job.
	for misses := 0; misses < 5 && ctx.Err() == nil; {
		switch m.poll(api, c.Owner, id) {
		case stopped:
			m.Lock()
			delete(m.jobs, id)
			m.Unlock()
			return
		case retry:
			misses++
		case sampled:
			misses = 0
		}
		time.Sleep(2 * time.Second)
	}
}
