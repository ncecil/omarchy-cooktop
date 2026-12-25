# Container usage on macOS

[Enable the optional build](../../README.md#include-container-usage-in-agents-optional) to include jobs in **Agents**. The launchers find the original command on the rest of the shell’s PATH. They pass the tool name, session marker and client PID to a per-user socket in `~/Library/Caches/ncecil.cooktop`. If Cooktop is closed or **Agent links** is off, the tools run as usual without registration.

- For `docker run` and `docker container run`, the launcher adds a temporary `--cidfile` in that private directory. The helper reads stats every two seconds for that ID through Docker Desktop’s local socket, including after detach. Commands with a custom ID file, Compose, builds and `exec` are skipped.
- For Dagger, the launcher sets a metrics endpoint on `127.0.0.1` with a random path for each invocation. The helper reads CPU and memory counters from OTLP metrics and counts each trace and span pair once. Existing OTLP exporter settings, nested Dagger sessions and explicit remote engines are skipped. CPU can take 10–20 seconds to appear.

The helper keeps counters in memory. Readings expire after nine seconds without updates. When you disable links or quit, it stops taking registrations and drops its measurements. If a Dagger client is still running, the helper acknowledges and discards its remaining uploads until it exits.

The sampler adds job measurements to an exact provider and session ID before ranking the top five. One busy core on an eight-core Mac contributes 12.5% CPU. Estimated RAM adds local process RSS and container memory, including cache. Shared pages and differences in sampling times can make the sum differ from the chart. Process counts include only local processes. The machine charts and **Worktrees & apps** already include the VM and get no extra usage.
