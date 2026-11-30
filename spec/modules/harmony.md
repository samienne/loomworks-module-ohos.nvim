# harmony module

How the harmony module implements the core module contract
(`specification.md` §8). Section numbers in this file are local.

## 1. Detection and identity

- **Marker file**: `build-profile.json5`. `detect()` reports
  `{ marker = "build-profile.json5" }` when present.
- **Keyed tools**: no. Cache keys are `"<variant>"` only. The module
  has a single default tool whose identity does not affect the cache
  key.
- **Languages**: `"arkts"`. Native `"c++"` step-through debug is not
  yet implemented — see BACKLOG.md.
- **Device-capable**: `has_devices = true`.

## 2. Variant mapping

Harmony configurations are named `auto:<product>-<target>-<abi>` (see
§3). All variants map to the first available configuration:

| Variant type | Configuration |
|--------------|---------------|
| `"debug"` | First available config |
| `"release"` | — |
| `"release_debug"` | — |

Single-config fallback applies for the single-config case.

## 3. Configurations from build-profile.json5

Auto-generated from `build-profile.json5` as the cross product of
products × module targets × ABI filters. Each canonical name is
`auto:<product>-<target>-<abi>` (e.g., `auto:default-default-arm64-v8a`,
`auto:ohos-default-armeabi-v7a`). Products and targets come from the
build-profile; ABI filters come from the product's
`externalNativeOptions.abiFilters`. Non-native projects (no ABI
filters) use `auto:<product>-<target>` without the ABI suffix.

Each harmony configuration stores:

| Field | Description |
|-------|-------------|
| `product` | Product name |
| `target` | Build target name |
| `abi` | Architecture string (or nil) |
| `mode` | `debug` or `release` |
| `runtime_os` | `HarmonyOS` or `OpenHarmony` |
| `modules` | Hvigor module names |
| `module_name` | Primary module for build dir path |

When `build-profile.json5` changes (product added, removed, ABI
filters changed), configurations that no longer match get
`_source_missing` treatment — they remain visible but marked as
unavailable. New combinations appear as new configurations.

## 4. Build directory

Implements `resolve_build_dir` to return hvigor's cmake build
directory:

```
{workspace_root}/{project_path}/{module}/.cxx/{product}/{target}/{mode}/{abi}/
```

The path is outside the standard `.nvim/build/` tree because hvigor
owns it. It must still be under `workspace_root` for deletion safety.

## 4a. Configuration / tool compatibility

Implements `validate_config_tool(configuration, tool) → ok, reason`
to enforce that the profile's harmony tool's claimed platform and arch
match the configuration's product. The check has two axes:

| Axis | Tool field | Configuration field | Notes |
|------|-----------|--------------------|-------|
| Platform | `tool.data.platform` | `configuration.module_config.runtime_os` | E.g. `"HarmonyOS"` vs `"OpenHarmony"` |
| Arch | `tool.data.arch` | `configuration.module_config.abi` | E.g. `"arm64-v8a"` vs `"armeabi-v7a"` |

Either mismatch fails. The failure reason concatenates each mismatching
axis (e.g. `"targets HarmonyOS but profile tool is OpenHarmony; ABI is
arm64-v8a but profile tool is armeabi-v7a"`).

Tools or configurations missing the relevant field are **permissive on
that axis** (no claim → no check). This preserves backwards compat with
legacy SDK fallback tools that don't expose `platform`/`arch` and with
older cache entries that pre-date the `runtime_os`/`abi` fields.

The arch axis is load-bearing for cross-module consistency: a profile
combining cmake + harmony from a shared SDK kit asserts both sides
produce artifacts for the same `(platform, arch)`. hvigor itself reads
ABI from `product.abiFilters` rather than the tool's claim, but a
divergence between the cmake-side arch and the harmony-side abi would
leave the resulting HAP unable to load the cmake-built shared libs.
Enforcement at the tool/config level catches the divergence before any
build runs.

Non-native configurations (no `abi` field) skip the arch check; only
platform is enforced. This is correct: ArkTS-only configs don't compile
native code, so arch doesn't apply.

## 5. Editable type_config fields

Implements `editable_type_config_fields()` to expose `cmake_env` as a
string→string dict editor:

```lua
function M.editable_type_config_fields()
    return {
        { name = "cmake_env", label = "Build environment",
          kind = "env_dict" },
    }
end
```

`cmake_env` values are passed to hvigor's cmake as environment
variables, with `${workspace_root}` expansion supported.

### 5.1 SDK env vars passed to hvigor

Every hvigor task invocation (configure / build / clean) carries
**both** SDK-path environment variables, set to the same SDK root:

- `DEVECO_SDK_HOME` — read by hvigor when targeting HarmonyOS
  (DevEco Studio's native target).
- `OHOS_BASE_SDK_HOME` — read by hvigor when targeting OpenHarmony.

The harmony module sets both unconditionally so the right one for
the active configuration's target gets picked up; the other is
harmlessly ignored. Setting them at task-time (rather than writing
`local.properties` into the project) keeps loomworks read-only
toward project files. Without `OHOS_BASE_SDK_HOME`, an
OpenHarmony-targeting profile fails hvigor sync with: *"Unable to
find 'sdk.dir' in 'local.properties' or 'OHOS_BASE_SDK_HOME' in
the system environment path."*

## 6. Device interface

Implements the full device interface (core device contract; see
`specification.md`). All device commands shell out to `hdc`, the
HarmonyOS device connector.

### 6.1 Commands

| Method | Command shape |
|--------|---------------|
| `list_devices` | `hdc list targets -v` (via the ohos device runner, below) |
| `device_install` | `hdc -t <serial> install <artifact>` (an unsigned HAP is refused first, §6.4) |
| `device_launch` | `hdc -t <serial> shell aa start -a <ability> -b <bundle>` |
| `device_stop` | `hdc -t <serial> shell aa force-stop -b <bundle>` |
| `device_pid` | `hdc -t <serial> shell pidof <bundle>` |
| `device_log_options` | validates and resolves the log options (§6.5); no command |
| `device_log` | `hdc -t <serial> shell hilog [-P pid]` (streaming) |
| `device_log_clear` | `hdc -t <serial> shell hilog -r` |

`hdc` is `tool_data.hdc`, which the ohos SDK provider resolves from the
installation (`sdk/default/openharmony/toolchains/hdc`). There is **no
`PATH` fallback** (core §17.7): without an SDK hdc, `list_devices` warns
and reports no devices. `list_devices` delegates to the ohos device
runner's `list_devices` spec and `parse_devices` parser (ohos.md §8.3;
core §18.10), so device listing is single-sourced: a device picked for a
HAP launch is the same Device a remote run uses, and verbose output gives
real online/offline state. hdc argv building and failure detection come
from the shared helper `lua/loomworks-module-ohos/hdc.lua` (ohos.md §8.1).

The `device_log` command is invoked through `shell hilog` (not the
top-level `hdc hilog` passthrough, which ignores filter flags). The
filtering strategy mirrors what DevEco Studio surfaces as "All logs
of selected App":

- `-P <pid>` — passed by core (`opts.pid`) once the app's PID has
  resolved, when `device_log_options` resolved `strict_pid` (prefilter
  `strict`, the default; §6.5). The primary volume reducer: it limits the stream to the
  app's own process across **all log types**, which is what the
  user actually wants when watching an app run. Native HarmonyOS
  code that logs through `OH_LOG_Print(LOG_CORE, ...)` comes through
  alongside ArkTS `LOG_APP` traffic, because both run in the same
  process.
- **No `-L <level>` at the device.** Hilog's `-L` flag interacts
  badly with native log paths in practice — some native lines users
  expect to see get suppressed even at `-L D`. Level filtering is
  done entirely client-side via the soft filter on the ring buffer,
  which is reliable, fast, and can be retuned live without
  restarting the stream.
- **No `-t <type>` filter**. Native log calls land on type `core`,
  not `app`, so restricting to `app` would silently drop half the
  stream.

`device_log(tool_data, serial, opts)` takes core's `{ pid?, options }`
(core §11.2); `options`, the resolved table, does not shape the command —
its `level` and `prefilter` are applied by core's client. No option value
ever becomes device command text.

The client-side prefilter (pid OR proc-contains-bundle) still runs
as defense-in-depth and to catch transient PID changes. When the
device honours `-P`, the prefilter is mostly redundant; when it
doesn't, the prefilter remains the correctness backstop.

#### 6.1.1 Soft-level changes mid-stream

The view starts at the `level` the log options resolved (§6.5).
Setting the level via `loomworks.set_device_log_level(...)` or
`:LoomworksDeviceLogLevel <D|I|W|E|F>` updates the **client-side
soft filter** on the live view. The ring buffer re-renders against
the new level; nothing is lost, no process is killed.

This makes loosening the level (`W` → `I`) genuinely recover
history — every record in the ring buffer is reconsidered. The
asymmetry that earlier hard-level filtering had is gone, since the
hilog stream is unfiltered by level and every line that ever came
through is in the buffer.

#### 6.1.2 Helper-process logs (`prefilter = app-related`)

Some apps spawn helper processes that emit hilog lines under a
different PID but for the same bundle. With prefilter `strict` (the
default), those lines are dropped on the device by `-P`. The log option
`prefilter = app-related` (or `all`) resolves `strict_pid = false`, so
`-P` is omitted from the hilog command; core's client-side prefilter
(pid OR proc-contains-bundle, or nothing for `all`) then becomes the only
PID guard, and helper-process logs flow through. Volume increases —
measurably on busy devices — so this is opt-in. (With an older core,
lw ≤ 0.2.3, that does not pass options, the editor setup option
`device_log_strict_pid = false` was the switch.)

`hdc` on Windows requires backslash-separated paths; the module
normalises `/` → `\` for install artifact paths.

### 6.2 Failure detection

`hdc` exits with status 0 even on failures. Without output parsing,
the build → deploy → install → launch chain falls through silently
on a failed install and the device launches the previously-installed
version of the app — the most confusing failure mode for the user.

All device command specs include a `check_output` hook that scans
stdout lines. Each candidate line is normalised first by `clean()`
which strips a leading `[INFO]`/`[WARN]`/`[ERROR]`/`[DEBUG]`-style
log tag (3+ word chars between brackets, so legacy `[F]` survives)
and then, if a `msg:` field is present, takes only the value of that
field. The cleaned form is then matched against three failure shapes:

- **Legacy markers**: raw line contains `[Fail]` anywhere, or starts
  with `[F]`. Emitted by some older hdc subcommands.
- **Plain `error:` lines**: cleaned form starts (case-insensitively)
  with `error:`. Emitted by some hdc subcommands directly.
- **`hdc install` `[INFO]`/`msg:` shape**: the wire format wraps the
  bundle-manager rejection inside an [INFO]-tagged log line, e.g.
  `[INFO]App install path:/data/local/tmp/foo.hap msg:error: failed
  to install bundle.`. After `clean()` strips the tag and takes the
  `msg:` value, the result starts with `error:` — caught by the same
  rule as the plain shape.

When a failure line is found, the hook aggregates immediately-following
`code:<N>` and `error:` lines (also through `clean()`, so `[INFO]`-tagged
continuations work) until a blank line breaks the block. The pieces
are concatenated into the surfaced error — DevEco Studio's
"Install Failed:" presentation, condensed onto one line. Example:

> `error: failed to install bundle. code:9568320 error: no signature file.`

### 6.3 `resolve_launch_info`

Extracts launch metadata from project files:

- `bundle_name` — from `app.json5`
- `ability_name` — from `module.json5`

Returned as a table passed to `device_launch()` as `launch_info`.

### 6.4 `resolve_artifact`

Locates the built HAP file within the hvigor output tree based on
the active product/target/mode.

A signed build leaves both `<module>-<product>-signed.hap` and
`<module>-<product>-unsigned.hap` there; the newest HAP that is not
`-unsigned.hap` wins, and an unsigned one is returned only when no other
exists.

**Unsigned HAP.** When the project's `build-profile.json5` has no
`signingConfigs` (`"signingConfigs": []`), hvigor logs `Will skip sign
'hos_hap'. No signingConfigs` and produces only `*-unsigned.hap`, which
the phone rejects (`code:9568320 error: no signature file.`).
`device_install` checks the artifact name (not the json5) and refuses it
before installing: its command is a local `hdc version` (no device
contact) whose `check_output` fails with

> `the HAP is unsigned: <project>/build-profile.json5 has no signingConfigs — sign it in DevEco Studio (File > Project Structure > Signing Configs, automatic signing) and rebuild`

### 6.5 hilog: records, filters, log options

hilog knowledge — line grammar, levels, session prefilter, soft filter,
option vocabulary and defaults — lives in
`lua/loomworks-module-ohos/hilog.lua`, shared by this module (HAP apps,
core §11) and the ohos device runner's log session (native executables,
ohos.md §8.5; core §18.13). Core's `device_log.lua` still carries its own
copy of the parser and filters for the editor view until core grows the
generic device-log seam (a `device_log_format` hook; deferred), at which
point the view will take them from here.

**Records.** Each line is sanitized (BOM, ANSI CSI/OSC/single-char
escapes, headless CSI remnants like `[41;155H`, C0 controls, trailing CR),
then parsed from `MM-DD HH:MM:SS.mmm PID TID LEVEL DOMAIN/PROC/TAG: msg`,
falling back to `DOMAIN/TAG: msg` (`proc = nil`). A line in neither form
is a **raw** record and is kept (it reveals connector problems).

**Session prefilter** (on receive; dropped records are gone). Raw records
always pass.

| Mode | Keeps a record when |
|------|---------------------|
| `pid` | pid matches (degrades to proc matching when no pid is known). Default for native executables: their proc column is truncated and system-domain records (`MUSL-LDSO`, `PARAM_WATCHER`) have none |
| `strict` | pid matches **and** proc matches the bundle / program name (degrades to whichever is known); drops pid-matched records without a proc column |
| `app-related` | pid matches **or** proc matches |
| `all` | always |

Proc matching compares against the name's last path segment and
accepts an exact match, `name.` / `name:` sub-process prefixes, hilog's
left-truncated proc column for long names (proc is a suffix), and a
right-truncated proc column (proc is a prefix of at least 6 characters —
device-seen: `api_unit_te` for a longer test program name).

**Line grammar note.** PROC never contains whitespace, so a proc-less
line whose message holds a slash (`C03F00/MUSL-LDSO: load /system/lib/x.so`)
parses as `DOMAIN/TAG: msg`.

**Soft filter** (on display; AND over every set field): minimum `level`
(`D < I < W < E < F`; `V` lowest), `tag` substring, `proc` substring (or
a proc match as above, so a full program name matches a truncated column),
`pid`, `grep` (Lua pattern the rendered line must match) and `exclude`
(Lua pattern it must not match). Raw records are hidden only by a
pattern.

**Log options** — the keys accepted in a launch configuration's
`device_log` table and in `lw … --log key=value` (core §18.13). Values
may be typed (JSON) or strings (CLI). An unknown key or bad value is
rejected with an error naming it and listing the known keys:

| Key | Values | Meaning |
|-----|--------|---------|
| `show` | `stdout` \| `hilog` \| `both` | What is shown live. HAP apps have no stdout: only `hilog` is accepted for them |
| `prefilter` | `pid` \| `strict` \| `app-related` \| `all` | Session prefilter mode |
| `level` | `D` \| `I` \| `W` \| `E` \| `F` (case-insensitive) | Soft-filter minimum level |
| `tag` | text | Soft filter: tag contains |
| `proc` | text | Soft filter: proc contains |
| `grep` | Lua pattern | Soft filter: rendered line matches |
| `exclude` | Lua pattern | Soft filter: rendered line does not match |
| `tail` | non-negative integer | Lines printed when hilog is shown on failure only |

Empty `tag` / `proc` / `grep` / `exclude` mean unset. Option values are
data only; none ever becomes device command text.

**App packages** (this module, core §11.2 `device_log_options`). Core's
client of a module-launched app receives only the level, and core applies
its own session prefilter, so an app takes only `show` (`hilog`),
`prefilter` (`strict`, `app-related` or `all`; core has no `pid` mode)
and `level`. The soft filters `tag`, `proc`, `grep`, `exclude` and `tail`
— which nothing would apply — and `prefilter = pid` are refused with an
error naming the key, never accepted unused. The options come from the
project's `device_log` table in its module section
(`projects.<p>.harmony.device_log`), then the launch configuration's, then
`--log`, later winning per key (core §11.3 "Log options").

`device_log_options(tool_data, options)` is pure (core §11.2): it resolves
the merged map against `hilog.DEFAULTS.hap` and returns
`{ level, prefilter, strict_pid }`, `strict_pid` true exactly when
`prefilter` is `strict` (§6.1.2). The editor setup options
`device_log_level` / `device_log_strict_pid` are module-global state and
so do not take part; they are read only when an older core (lw ≤ 0.2.3)
calls the hook without options.

**Defaults by target type** (`hilog.DEFAULTS`):

| | `.hap` app (this module) | native executable (ohos runner) |
|--|--|--|
| `show` | `hilog` — the view opens live | `stdout` live; hilog captured and printed filtered (last `tail` lines) only on failure or crash |
| `prefilter` | `strict` (`app-related` / `all` drop `-P`, §6.1.2) | `pid` (the stream is already restricted by `-P`; proc is unreliable for native programs) |
| `level` | `I` | `W` while hilog is shown only on failure; `I` when `show` is `hilog` or `both` |
| `tail` | refused | 30 |

The resolved show policy is core's `{ program, log, tail }`: `stdout` →
`{ live, on_failure }`, `hilog` → `{ off, live }`, `both` → `{ live, live }`
(HAP: always `{ off, live }`). The full prefiltered hilog of a runner run is
always saved to `device.log` in the run folder, independent of `show` and
of the soft filter.

## 7. LSP integration

Emits `lsp_configs` entries for clangd. Always sets
`binary_required = true` — stock PATH clangd cannot resolve
HarmonyOS platform headers, so falling back is actively wrong.

The clangd binary is provided by the active profile's SDK (see
[`spec/sdks/ohos.md`](../sdks/ohos.md)). The module queries the SDK
for native capabilities and propagates `clangd_path` + sysroot flags
into the `lsp_configs` entry. `compile_commands_dir` resolves to the
ConfigUnit's build directory (the hvigor-generated `.cxx` tree).

## 8. Debug integration

Module language is `"arkts"`. Native (`"c++"`) device debug via
lldb-server is designed in BACKLOG.md and not yet implemented.
ArkTS step-through debug is a larger effort also tracked in BACKLOG.
