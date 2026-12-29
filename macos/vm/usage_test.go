package main

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	common "go.opentelemetry.io/proto/otlp/common/v1"
	otlp "go.opentelemetry.io/proto/otlp/metrics/v1"
	"google.golang.org/protobuf/proto"
)

const copper = "Codex:11111111-1111-1111-1111-111111111111"
const indigo = "Cursor:22222222-2222-2222-2222-222222222222"

func TestSessionTotals(t *testing.T) {
	now := time.Now()
	m := meter{jobs: make(map[string]*usage)}
	m.record("a", copper, daggerTask, true, point{now.Add(-5 * time.Second), 42}, now)
	m.record("a", copper, daggerTask, true, point{now, 5000042}, now)
	m.record("a", copper, daggerTask, true, point{now, 9000000}, now)
	m.record("a", copper, daggerTask, true, point{now.Add(-time.Second), 2}, now)
	m.record("a", copper, daggerTask, false, point{now, 1000}, now)
	m.record("a", copper, daggerTask, false, point{now.Add(-time.Second), 2000}, now)
	m.record("b", copper, dockerTask, false, point{now, 500}, now)
	m.record("c", indigo, dockerTask, false, point{now, 2500}, now)
	m.record("d", indigo, dockerTask, false, point{now.Add(-10 * time.Second), 1}, now)
	m.record("e", indigo, dockerTask, false, point{now.Add(5 * time.Second), 1}, now)
	m.record("f", indigo, dockerTask, false, point{now, -1}, now)
	want := [][5]string{{copper, "1 Dagger execution · 1 Docker container", "2", "1000", "1500"}, {indigo, "1 Docker container", "1", "0", "2500"}}
	if got := m.snapshot(now); !slices.Equal(got, want) {
		t.Fatalf("unexpected totals %v", got)
	}
	m.record("a", indigo, daggerTask, false, point{now, 1000}, now)
	if got := m.snapshot(now); got[0] != [5]string{copper, "1 Docker container", "1", "0", "500"} || got[1] != want[1] {
		t.Fatalf("conflict %v", got)
	}
	if len(m.snapshot(now.Add(stale+time.Second))) != 0 || len(m.jobs) != 0 {
		t.Fatal("stale rows retained")
	}
}

func TestCounterRestart(t *testing.T) {
	m := meter{jobs: make(map[string]*usage)}
	now := time.Now()
	for i, n := range []int64{4000000, 1, 3000001} {
		at := now.Add(time.Duration(i) * 2 * time.Second)
		m.record("test", copper, dockerTask, true, point{at, n}, at)
		if i < 2 && len(m.snapshot(at)) != 0 {
			t.Fatal("charged an incomplete interval")
		}
	}
	if got := m.snapshot(now.Add(4 * time.Second)); len(got) != 1 || got[0][3] != "1500" {
		t.Fatalf("bad reset %v", got)
	}
}

func gauge(name string, stamp time.Time, n int64, span string) *otlp.Metric {
	attr := func(k, v string) *common.KeyValue {
		return &common.KeyValue{Key: "dagger.io/metrics." + k,
			Value: &common.AnyValue{Value: &common.AnyValue_StringValue{StringValue: v}}}
	}
	return &otlp.Metric{Name: name, Data: &otlp.Metric_Gauge{Gauge: &otlp.Gauge{
		DataPoints: []*otlp.NumberDataPoint{{
			Attributes:   []*common.KeyValue{attr("trace", strings.Repeat("1", 32)), attr("span", span)},
			TimeUnixNano: uint64(stamp.UnixNano()), Value: &otlp.NumberDataPoint_AsInt{AsInt: n},
		}},
	}}}
}

func TestDaggerRoutes(t *testing.T) {
	now := time.Now()
	span := strings.Repeat("a", 16)
	body, err := proto.Marshal(&otlp.MetricsData{ResourceMetrics: []*otlp.ResourceMetrics{{
		ScopeMetrics: []*otlp.ScopeMetrics{{Metrics: []*otlp.Metric{
			gauge(cpuName, now.Add(-5*time.Second), 500, span), gauge(cpuName, now, 2500500, span),
			gauge(memoryName, now, 2345, span), gauge("other", now, 3000, span),
			gauge(memoryName, now, 3000, ""), gauge(memoryName, now, 3000, strings.Repeat("0", 16)),
		}}},
	}}})
	if err != nil {
		t.Fatal(err)
	}
	r := receiver{clients: map[string]client{"/job1": {Owner: copper}, "/job2": {Owner: indigo}},
		meter: &meter{jobs: make(map[string]*usage)}, capacity: make(chan struct{}, 1)}
	post := func(path, kind string, buf []byte, want int) {
		t.Helper()
		req := httptest.NewRequest("POST", path, bytes.NewReader(buf))
		req.Header.Set("Content-Type", kind)
		resp := httptest.NewRecorder()
		r.ServeHTTP(resp, req)
		if resp.Code != want {
			t.Errorf("got %d want %d", resp.Code, want)
		}
	}
	const kind = "application/x-protobuf"
	post("/unknown", kind, body, 404)
	post("/job1", "text/plain", body, 415)
	post("/job1", kind, []byte{255}, 400)
	post("/job1", kind, make([]byte, maxBody+1), 413)
	if len(r.meter.jobs) != 0 {
		t.Fatal("invalid export charged")
	}
	post("/job1", kind, body, 200)
	post("/job1", kind, body, 200)
	if got := r.meter.snapshot(now); len(got) != 1 || got[0] != [5]string{copper, "1 Dagger execution", "1", "500", "2345"} {
		t.Fatalf("bad gauges %v", got)
	}
	post("/job2", kind, body, 200)
	if len(r.meter.snapshot(now)) != 0 {
		t.Fatal("charged one span to multiple clients")
	}
	r.discard()
	post("/job1", kind, body, 200)
	post("/unknown", kind, body, 404)
	if r.clients["/job1"].Owner != "" || len(r.meter.jobs) > 0 {
		t.Fatal("retained owner or metrics on exit")
	}
}

type transport func(*http.Request) (*http.Response, error)

func (fn transport) RoundTrip(req *http.Request) (*http.Response, error) { return fn(req) }

func TestDockerStats(t *testing.T) {
	id := strings.Repeat("a", 64)
	now := time.Now()
	m := meter{jobs: make(map[string]*usage)}
	code := 200
	data := func(ago time.Duration, total int64, id string) string {
		return fmt.Sprintf(`{"id":%q,"read":%q,"cpu_stats":{"cpu_usage":{"total_usage":%d}},"memory_stats":{"usage":500}}`,
			id, now.Add(-ago).Format(time.RFC3339Nano), total)
	}
	body := data(2*time.Second, 1000000000, id)
	api := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		if r.Method != "GET" || r.URL.RequestURI() != "/v1.41/containers/"+id+"/stats?stream=false&one-shot=true" {
			t.Fatalf("unexpected Docker request %s", r.URL)
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	if m.poll(api, copper, "../bad") != stopped || m.poll(api, copper, id) != sampled {
		t.Fatal("ID check or first sample failed")
	}
	body = data(0, 2400000000, "")
	if m.poll(api, copper, id) != sampled {
		t.Fatal("missing ID field on local response")
	}
	if got := m.snapshot(now); len(got) != 1 || got[0] != [5]string{copper, "1 Docker container", "1", "700", "500"} {
		t.Fatalf("bad docker stats %v", got)
	}
	body = data(0, 3000000000, "different")
	if m.poll(api, copper, id) != stopped {
		t.Fatal("mismatched id")
	}
	body = "{}"
	if m.poll(api, copper, id) != retry {
		t.Fatal("empty stats")
	}
	code = 404
	if m.poll(api, copper, id) != stopped {
		t.Fatal("missing container")
	}
}
