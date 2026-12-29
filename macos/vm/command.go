package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
)

type client struct {
	Kind, Owner string
	PID         int
}

func (c client) alive() bool { return c.PID > 1 && syscall.Kill(c.PID, 0) == nil }

var marker = regexp.MustCompile("^(Codex|Claude Code|Cursor):[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$")
var endpoint = regexp.MustCompile("^http://127[.]0[.]0[.]1:[0-9]{1,5}" + metricsPath + "[A-Z2-7]{26,}$")

func session() string {
	var owner string
	for _, item := range [][2]string{{"CODEX_THREAD_ID", "Codex"}, {"CLAUDE_CODE_SESSION_ID", "Claude Code"}, {"CURSOR_CONVERSATION_ID", "Cursor"}} {
		if id := item[1] + ":" + os.Getenv(item[0]); marker.MatchString(id) {
			if owner != "" {
				return "" // ambiguous nested agents
			}
			owner = id
		}
	}
	return owner
}

// Resolve the original program on this invocation's PATH, including
// version-manager installations. Exclude only Cooktop's own launchers.
func original(name string) (string, error) {
	path, err := os.Executable()
	if err != nil {
		return "", err
	}
	self, err := os.Stat(path)
	if err != nil {
		return "", err
	}
	var executable string
	var dirs []string
	for _, d := range filepath.SplitList(os.Getenv("PATH")) {
		f := filepath.Join(d, name)
		info, err := os.Stat(f)
		if err == nil && os.SameFile(self, info) {
			continue
		}
		dirs = append(dirs, d)
		if executable == "" && err == nil && !info.IsDir() && syscall.Access(f, 1) == nil {
			executable = f
		}
	}
	if executable == "" {
		return "", errors.New("original executable not found on PATH")
	}
	os.Setenv("PATH", strings.Join(dirs, string(os.PathListSeparator)))
	return executable, nil
}

func localDocker(context, host string) bool {
	return (context == "" || context == "desktop-linux" || context == "default") &&
		(host == "" || host == "unix://"+dockerSocket() || host == "unix:///var/run/docker.sock")
}

func configured(args []string) bool {
	// Keep credentials, exporters and nested Dagger traffic on their normal route.
	for _, kv := range os.Environ() {
		if strings.HasPrefix(kv, "OTEL_EXPORTER_OTLP_") || strings.HasPrefix(kv, "OTEL_METRICS_EXPORTER=") {
			return true
		}
	}
	if os.Getenv("DAGGER_SESSION_PORT") != "" || strings.EqualFold(os.Getenv("OTEL_SDK_DISABLED"), "true") ||
		os.Getenv("DAGGER_CLOUD_ENGINE") != "" || !localDocker(os.Getenv("DOCKER_CONTEXT"), os.Getenv("DOCKER_HOST")) {
		return true
	}
	host := os.Getenv("DAGGER_ENGINE")
	if host == "" {
		host = os.Getenv("_EXPERIMENTAL_DAGGER_RUNNER_HOST")
	}
	for i, v := range args {
		if v == "--cloud" || strings.HasPrefix(v, "--cloud=") {
			return true
		}
		if v == "--engine" && i+1 < len(args) {
			host = args[i+1]
		}
		if value, ok := strings.CutPrefix(v, "--engine="); ok {
			host = value
		}
	}
	if host == "" {
		return false
	}
	scheme, _, _ := strings.Cut(host, "://")
	return !slices.Contains([]string{"image", "image+docker", "docker-image", "container", "container+docker", "docker-container"}, scheme)
}

// Return the index immediately after 'run'. Other Docker commands, remote
// endpoints and callers that already manage a CID file pass through untouched.
func dockerRun(args []string) int {
	context, host := os.Getenv("DOCKER_CONTEXT"), os.Getenv("DOCKER_HOST")
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--context", "-c", "--host", "-H":
			if i+1 >= len(args) {
				return 0
			}
			if args[i] == "--context" || args[i] == "-c" {
				context = args[i+1]
			} else {
				host = args[i+1]
			}
			i += 2
		default:
			if v, ok := strings.CutPrefix(args[i], "--context="); ok {
				context = v
				i++
				continue
			}
			if v, ok := strings.CutPrefix(args[i], "--host="); ok {
				host = v
				i++
				continue
			}
			if !localDocker(context, host) {
				return 0
			}
			if args[i] == "container" {
				i++
			}
			if i >= len(args)-1 || args[i] != "run" {
				return 0
			}
			for _, arg := range args[i+1:] {
				if arg == "--cidfile" || strings.HasPrefix(arg, "--cidfile=") || arg == "--help" {
					return 0
				}
			}
			return i + 1
		}
	}
	return 0
}

func register(dir string, c client) string {
	conn, err := net.DialTimeout("unix", filepath.Join(dir, "launch.sock"), 100*time.Millisecond)
	if err != nil {
		return ""
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(150 * time.Millisecond))
	var token string
	if json.NewEncoder(conn).Encode(c) != nil || json.NewDecoder(conn).Decode(&token) != nil {
		return ""
	}
	return token
}

func instrument(dir, name string, args []string) []string {
	c := client{name, session(), os.Getpid()}
	if c.Owner == "" || os.Getenv("COOKTOP_VM_DISABLE") == "1" {
		return args
	}
	if info, err := os.Lstat(filepath.Join(dir, "launch.sock")); err != nil || info.Mode()&os.ModeSocket == 0 {
		return args
	}
	switch name {
	case "dagger":
		if len(args) == 0 || slices.Contains([]string{"version", "help", "--version", "--help", "-h"}, args[0]) || configured(args) {
			return args
		}
		url := register(dir, c)
		if endpoint.MatchString(url) {
			os.Setenv("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", url)
			os.Setenv("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL", "http/protobuf")
		}
	case "docker":
		at := dockerRun(args)
		if at == 0 {
			return args
		}
		if info, err := os.Stat(dockerSocket()); err != nil || info.Mode()&os.ModeSocket == 0 {
			return args
		}
		// Do not add a CLI option if the agent sandbox can't write the file.
		f, err := os.CreateTemp(dir, "probe-")
		if err != nil {
			return args
		}
		f.Close()
		os.Remove(f.Name())
		file := register(dir, c)
		if filepath.Dir(file) == dir && cidFile.MatchString(filepath.Base(file)) {
			return slices.Insert(args, at, "--cidfile", file)
		}
	}
	return args
}

// exec retains the caller's terminal, signals, arguments, exit code and PID.
// Neither the command line nor the rest of the environment goes to Cooktop.
func run(name string) error {
	program, err := original(name)
	if err != nil {
		return err
	}
	args := os.Args[1:]
	if dir, err := stateDir(); err == nil {
		args = instrument(dir, name, args)
	}
	return syscall.Exec(program, append([]string{program}, args...), os.Environ())
}

func main() {
	name := filepath.Base(os.Args[0])
	if name == "docker" || name == "dagger" {
		if err := run(name); err != nil {
			fmt.Fprintln(os.Stderr, name+":", err)
			os.Exit(127)
		}
		return
	}
	if len(os.Args) != 2 || os.Args[1] != "--collect" {
		os.Exit(2)
	}
	if err := collect(); err != nil {
		os.Exit(1)
	}
}
