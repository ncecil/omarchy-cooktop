package main

import (
	"io"
	"net/http"
	"regexp"
	"sync"
	"time"

	otlp "go.opentelemetry.io/proto/otlp/metrics/v1"
	"google.golang.org/protobuf/proto"
)

const (
	daggerTask  = "Dagger execution"
	metricsPath = "/v1/metrics/"
	maxBody     = 2 << 20
	cpuName     = "dagger.io/metrics.cpustat.usage"
	memoryName  = "dagger.io/metrics.memory.current"
)

var traceID = regexp.MustCompile("^[a-f0-9]{32}$")
var spanID = regexp.MustCompile("^[a-f0-9]{16}$")

type receiver struct {
	sync.Mutex
	clients  map[string]client
	meter    *meter
	capacity chan struct{}
}

// Only a local launcher can create a route. Each invocation gets a random
// path. Never use a session UUID as a URL, header, container label or log.
func (r *receiver) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	r.Lock()
	c, ok := r.clients[req.URL.Path]
	r.Unlock()
	if !ok || req.Method != http.MethodPost {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if c.Owner == "" {
		io.Copy(io.Discard, io.LimitReader(req.Body, maxBody))
		w.Header().Set("Content-Type", "application/x-protobuf")
		w.WriteHeader(http.StatusOK)
		return
	}
	if req.Header.Get("Content-Type") != "application/x-protobuf" || req.Header.Get("Content-Encoding") != "" {
		w.WriteHeader(http.StatusUnsupportedMediaType)
		return
	}
	select {
	case r.capacity <- struct{}{}:
		defer func() { <-r.capacity }()
	default:
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, req.Body, maxBody))
	if err != nil {
		w.WriteHeader(http.StatusRequestEntityTooLarge)
		return
	}
	if !r.meter.ingest(c.Owner, body, time.Now()) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	w.Header().Set("Content-Type", "application/x-protobuf")
	w.WriteHeader(http.StatusOK)
}

func (m *meter) ingest(owner string, body []byte, now time.Time) bool {
	// OTLP's ExportMetricsServiceRequest and MetricsData both carry repeated
	// ResourceMetrics in field 1. No dependency on the RPC server is needed.
	var data otlp.MetricsData
	opts := proto.UnmarshalOptions{DiscardUnknown: true, RecursionLimit: 16}
	if len(body) == 0 || opts.Unmarshal(body, &data) != nil {
		return false
	}
	for _, resource := range data.ResourceMetrics {
		for _, scope := range resource.ScopeMetrics {
			for _, metric := range scope.Metrics {
				if metric.Name != cpuName && metric.Name != memoryName {
					continue
				}
				for _, p := range metric.GetGauge().GetDataPoints() {
					v, ok := p.Value.(*otlp.NumberDataPoint_AsInt)
					if !ok || p.Flags&1 != 0 {
						continue
					}
					var trace, span string
					for _, attr := range p.Attributes {
						switch attr.Key {
						case "dagger.io/metrics.trace":
							trace = attr.Value.GetStringValue()
						case "dagger.io/metrics.span":
							span = attr.Value.GetStringValue()
						}
					}
					if !traceID.MatchString(trace) || !spanID.MatchString(span) ||
						trace == "00000000000000000000000000000000" || span == "0000000000000000" {
						continue
					}
					m.record(trace+"/"+span, owner, daggerTask, metric.Name == cpuName,
						point{time.Unix(0, int64(p.TimeUnixNano)), v.AsInt}, now)
				}
			}
		}
	}
	return true
}
