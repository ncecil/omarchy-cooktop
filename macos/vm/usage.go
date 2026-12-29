// cooktop-vm sends guest activity to the sampler. It never divides a VM's
// host counters or treats the engine, a CLI connection or a cache hit as a job.
package main

import (
	"math"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	maxJobs    = 512
	maxClients = 64
	stale      = 9 * time.Second
)

type point struct {
	at time.Time
	n  int64
}

type usage struct {
	owner  string
	task   string
	cpu    []point // cumulative microseconds, oldest first
	memory point   // current cgroup bytes
	seen   time.Time
}

type meter struct {
	sync.Mutex
	jobs map[string]*usage
}

// Dagger samples roughly every five seconds. Docker is polled every two.
// Count a counter only once, including with duplicate or delayed exports.
func (m *meter) record(key, owner, task string, cpu bool, p point, now time.Time) {
	if p.n < 0 || now.Sub(p.at) > stale || p.at.After(now.Add(2*time.Second)) {
		return
	}
	m.Lock()
	defer m.Unlock()
	if m.jobs == nil {
		return
	}
	j := m.jobs[key]
	if j == nil {
		if len(m.jobs) >= maxJobs {
			return
		}
		j = &usage{owner: owner, task: task}
		m.jobs[key] = j
	}
	if j.owner != owner || j.task != task {
		j.owner = "" // conflicting claims stay unassigned
		return
	}
	j.seen = now
	if !cpu {
		if p.at.After(j.memory.at) {
			j.memory = p
		}
		return
	}
	if n := len(j.cpu); n > 0 {
		if !p.at.After(j.cpu[n-1].at) {
			return
		}
		if p.n < j.cpu[n-1].n {
			j.cpu = nil
		}
	}
	j.cpu = append(j.cpu, p)
	if len(j.cpu) > 8 {
		j.cpu = j.cpu[1:]
	}
}

func (j *usage) millicores(now time.Time) int64 {
	if len(j.cpu) < 2 {
		return 0
	}
	end := j.cpu[len(j.cpu)-1]
	if now.Sub(end.at) > stale {
		return 0
	}
	for i := len(j.cpu) - 2; i >= 0; i-- {
		start := j.cpu[i]
		elapsed := end.at.Sub(start.at)
		if elapsed < 1500*time.Millisecond {
			continue
		}
		if elapsed > stale {
			break
		}
		// One core = one guest CPU-second per wall-clock second.
		rate := float64(end.n-start.n) / elapsed.Seconds() / 1000
		if rate > 1024000 {
			return 0
		}
		return int64(math.Round(rate))
	}
	return 0
}

type total struct {
	tasks       map[string]int
	count       int
	cpu, memory int64
}

func (s *total) summary() string {
	names := make([]string, 0, len(s.tasks))
	for task := range s.tasks {
		names = append(names, task)
	}
	sort.Strings(names)
	for i, name := range names {
		count := s.tasks[name]
		names[i] = strconv.Itoa(count) + " " + name
		if count > 1 {
			names[i] += "s"
		}
	}
	return strings.Join(names, " · ")
}

// Session marker, task summary, job count, millicores, bytes.
// The Blood sampler resolves only known sessions and ranks them with its
// regular five-row cutoff. No titles, paths or arguments cross this pipe.
func (m *meter) snapshot(now time.Time) [][5]string {
	m.Lock()
	defer m.Unlock()
	sums := make(map[string]*total)
	for key, j := range m.jobs {
		if now.Sub(j.seen) > stale {
			delete(m.jobs, key)
			continue
		}
		if j.owner == "" {
			continue
		}
		cpu, memory := j.millicores(now), int64(0)
		if now.Sub(j.memory.at) <= stale && j.memory.n < 1<<52 {
			memory = j.memory.n
		}
		if cpu == 0 && memory == 0 {
			continue
		}
		sum := sums[j.owner]
		if sum == nil {
			sum = &total{tasks: make(map[string]int)}
			sums[j.owner] = sum
		}
		sum.tasks[j.task]++
		sum.count++
		sum.cpu += cpu
		sum.memory += memory
	}
	rows := make([][5]string, 0, len(sums))
	for id, sum := range sums {
		rows = append(rows, [5]string{id, sum.summary(), strconv.Itoa(sum.count),
			strconv.FormatInt(sum.cpu, 10), strconv.FormatInt(sum.memory, 10)})
	}
	sort.Slice(rows, func(i, j int) bool { return rows[i][0] < rows[j][0] })
	if len(rows) > maxClients {
		rows = rows[:maxClients]
	}
	return rows
}
