package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func cleanSession(t *testing.T) {
	t.Helper()
	for _, name := range []string{"CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID", "CURSOR_CONVERSATION_ID",
		"DOCKER_CONTEXT", "DOCKER_HOST", "DAGGER_ENGINE", "DAGGER_CLOUD_ENGINE", "_EXPERIMENTAL_DAGGER_RUNNER_HOST",
		"DAGGER_SESSION_PORT", "OTEL_SDK_DISABLED", "COOKTOP_VM_DISABLE"} {
		t.Setenv(name, "")
	}
	for _, entry := range os.Environ() {
		if strings.HasPrefix(entry, "OTEL_EXPORTER_OTLP_") || strings.HasPrefix(entry, "OTEL_METRICS_EXPORTER=") {
			name, _, _ := strings.Cut(entry, "=")
			t.Setenv(name, "")
			os.Unsetenv(name)
		}
	}
}

func TestLocalDockerRuns(t *testing.T) {
	cleanSession(t)
	cases := map[string]int{
		"run image": 1, "container run --rm image": 2, "--context desktop-linux run image": 3,
		"-H unix:///var/run/docker.sock container run image": 4, "--context=default run image": 2,
		"run --cidfile /tmp/user image": 0, "run --cidfile=foo image": 0, "run --help": 0,
		"build .": 0, "compose run image": 0, "exec x ls": 0, "container run": 0,
		"--context remote run image": 0, "--host=tcp://remote run image": 0, "-H ssh://remote run image": 0,
	}
	for args, want := range cases {
		if got := dockerRun(strings.Fields(args)); got != want {
			t.Errorf("%q got %d want %d", args, got, want)
		}
	}
	t.Setenv("DOCKER_HOST", "ssh://remote")
	if dockerRun([]string{"run", "image"}) != 0 {
		t.Fatal("remote host")
	}
}

func TestExistingConfiguration(t *testing.T) {
	cleanSession(t)
	if session() != "" || configured(nil) {
		t.Fatal("expected unmarked, unconfigured shell")
	}
	t.Setenv("CODEX_THREAD_ID", "not a uuid")
	t.Setenv("CURSOR_CONVERSATION_ID", strings.TrimPrefix(indigo, "Cursor:"))
	if session() != indigo {
		t.Fatal("missing marker")
	}
	t.Setenv("CODEX_THREAD_ID", strings.TrimPrefix(copper, "Codex:"))
	if session() != "" {
		t.Fatal("nested agent ambiguity")
	}
	t.Setenv("CURSOR_CONVERSATION_ID", "")
	if session() != copper {
		t.Fatal("wrong session")
	}
	if !configured([]string{"--engine=ssh://remote"}) || !configured([]string{"--cloud"}) || !configured([]string{"--cloud=true"}) ||
		configured([]string{"--engine", "container+docker://local"}) {
		t.Fatal("engine filtering")
	}
	for _, name := range []string{"OTEL_EXPORTER_OTLP_ENDPOINT", "OTEL_EXPORTER_OTLP_HEADERS",
		"OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "OTEL_METRICS_EXPORTER", "DAGGER_SESSION_PORT", "OTEL_SDK_DISABLED",
		"DOCKER_HOST", "DOCKER_CONTEXT"} {
		t.Run(name, func(t *testing.T) {
			t.Setenv(name, "true")
			if !configured(nil) {
				t.Fatal("must preserve existing telemetry or nested invocation")
			}
		})
	}
}

func TestLaunchRegistration(t *testing.T) {
	cleanSession(t)
	// Keep the path short enough for Darwin's Unix socket limit.
	home, err := os.MkdirTemp("/tmp", "ct-vm-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(home)
	t.Setenv("HOME", home)
	t.Setenv("XDG_CACHE_HOME", home)
	dir, err := stateDir()
	if err != nil {
		t.Fatal(err)
	}
	if err = os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("CODEX_THREAD_ID", strings.TrimPrefix(copper, "Codex:"))
	args := []string{"run", "--rm", "image", "two words", ""}
	if !slices.Equal(instrument(dir, "docker", args), args) {
		t.Fatal("collector absent")
	}
	if err = os.MkdirAll(filepath.Dir(dockerSocket()), 0700); err != nil {
		t.Fatal(err)
	}
	docker, err := net.Listen("unix", dockerSocket())
	if err != nil {
		t.Fatal(err)
	}
	defer docker.Close()
	socket, err := net.Listen("unix", filepath.Join(dir, "launch.sock"))
	if err != nil {
		t.Fatal(err)
	}
	defer socket.Close()
	r := receiver{clients: make(map[string]client), meter: &meter{jobs: make(map[string]*usage)}}
	const host = "http://127.0.0.1:12345"
	cid := filepath.Join(dir, "cid-"+rand.Text())
	go func() {
		conn, err := socket.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		var c client
		if json.NewDecoder(conn).Decode(&c) == nil && c == (client{"docker", copper, os.Getpid()}) {
			json.NewEncoder(conn).Encode(cid)
		}
	}()
	t.Setenv("COOKTOP_VM_DISABLE", "1")
	if !slices.Equal(instrument(dir, "docker", args), args) {
		t.Fatal("opt out ignored")
	}
	t.Setenv("COOKTOP_VM_DISABLE", "")
	got := instrument(dir, "docker", args)
	if len(got) != len(args)+2 || got[0] != "run" || got[1] != "--cidfile" || filepath.Dir(got[2]) != dir ||
		!cidFile.MatchString(filepath.Base(got[2])) || !slices.Equal(got[3:], args[1:]) {
		t.Fatalf("bad arguments %q", got)
	}
	if got[2] != cid {
		t.Fatal("wrong cidfile")
	}
	go r.accept(context.Background(), socket, dir, host)
	cmd := []string{"call", "hello"}
	for _, name := range []string{"OTEL_EXPORTER_OTLP_METRICS_ENDPOINT", "OTEL_EXPORTER_OTLP_METRICS_PROTOCOL"} {
		t.Setenv(name, "")
		os.Unsetenv(name)
	}
	if !slices.Equal(instrument(dir, "dagger", cmd), cmd) {
		t.Fatal("changed arguments")
	}
	url := os.Getenv("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT")
	if !strings.HasPrefix(url, host+metricsPath) || strings.Contains(url, copper) ||
		os.Getenv("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL") != "http/protobuf" {
		t.Fatal("missing route")
	}
	r.Lock()
	c := r.clients[strings.TrimPrefix(url, host)]
	r.Unlock()
	if c != (client{"dagger", copper, os.Getpid()}) {
		t.Fatal("wrong client")
	}
	socket.Close()
	os.Unsetenv("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT")
	os.Unsetenv("OTEL_EXPORTER_OTLP_METRICS_PROTOCOL")
	instrument(dir, "dagger", cmd)
	if os.Getenv("OTEL_EXPORTER_OTLP_METRICS_ENDPOINT") != "" {
		t.Fatal("collector offline")
	}
	if err = os.Chmod(dir, 0755); err != nil {
		t.Fatal(err)
	}
	if _, err = stateDir(); err == nil {
		t.Fatal("public cache accepted")
	}
	r.Lock()
	r.clients["expired"] = client{PID: -1}
	r.Unlock()
	r.reap()
	r.Lock()
	defer r.Unlock()
	if len(r.clients) != 1 || r.clients[strings.TrimPrefix(url, host)] != c {
		t.Fatal("wrong endpoints reaped")
	}
}
