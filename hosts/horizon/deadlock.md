# Deadlock on Proton

The Proton side of running Deadlock on horizon: the two compatibility tools,
the experimental ntdll patches, how they are built and tested, and how to
switch between them. Host tuning (THP, C-states while GameMode runs) is in
[NOTES.md](NOTES.md); the game-settings profiles are applied by
`assets/scripts/deadlock-cpu-tune.sh`.

## Compatibility tools

Both are in `programs.steam.extraCompatPackages` in `configuration.nix`.

| Steam name | Package | Contents |
|---|---|---|
| GE-Proton-Deadlock | `pkgs/proton-ge-deadlock.nix` | BP602's [GE-Proton11-19-deadlock](https://github.com/BP602/proton-ge-deadlock) release, unchanged: GE-Proton 11-19 with the Wine and lsteamclient patches from HoppCX/deadlock-linux-optimizations. The default and the fallback. |
| GE-Proton-Deadlock-Lab | `pkgs/proton-ge-deadlock-lab/` | The same release with the 64-bit ntdll (`ntdll.so`, `ntdll.dll`) rebuilt from the release's own sources plus five patches. Experimental. The fourth adds a code warmer and the fifth a data warmer; both stay off unless the launch options enable them. |

Launch options for either, with the settings wrapper from
[Game settings profiles](#game-settings-profiles):

```
WINE_QPC_TSC_UNORDERED=1 PROTON_ENABLE_WAYLAND=1 deadlock-cpu-tune --performance-plus --complock -- gamemoderun nvidia-offload %command% -vulkan
```

`PROTON_ENABLE_WAYLAND=1` runs the game on Wine's native Wayland driver
instead of XWayland. The fight replay results in this file were all measured
with it; it hasn't been compared with XWayland on the replay. Presentation
isn't where the frame time goes: under XWayland, Hyprland direct scanout gained
nothing measurable ([NOTES.md](NOTES.md)). To try
[Smooth Motion](#frame-generation-smooth-motion), put
`NVPRESENT_ENABLE_SMOOTH_MOTION=1` in front.

## Game settings profiles

`deadlock-cpu-tune` writes one profile into `game/citadel/gameinfo.gi`. The
Home Manager command wraps `assets/scripts/deadlock-cpu-tune.sh`. In the launch
options above it is a wrapper: before every launch it applies the profile and
flags it is given, then starts the game. Game updates and "Verify integrity of
game files" restore the stock file, so the profile stays applied without
reruns. Applying takes under a second. If it fails, the game still starts and a
desktop notification points to `~/.local/state/deadlock-cpu-tune.log`. The
wrapper finds `gameinfo.gi` from the game's path in Steam's command.

By hand, quit Deadlock, run one of the commands below and relaunch. No Proton
rebuild is needed.

| Command | Changes relative to the preceding profile |
|---|---|
| `deadlock-cpu-tune` | CPU profile: particles, animation, physics and entity updates. Some values are already defaults or set by the server. |
| `deadlock-cpu-tune --balanced` | Reduces clutter, grass, wind and low-priority lights. |
| `deadlock-cpu-tune --competitive` | Filters invisible scene objects, defers particle job synchronization, increases shadow size culling and mounts a private pack replacing 11 decorative effects. |
| `deadlock-cpu-tune --performance` | Experimental: batches eligible sorted particles, disables LOD crossfades and staggers cached drop-shadow updates. |
| `deadlock-cpu-tune --performance-plus` | Experimental: also sets a 20 ms minimum particle simulation step. Render FPS is not capped. |

`--complock` adds CompLock's Particle Pruning (stock tracers and hit effects)
and sound stack update cap to any profile; see [Mod packs](#mod-packs).

To undo both experiments, use `--competitive` instead of `--performance-plus`.
Each run replaces the managed blocks rather than stacking them. CPU and
Balanced without `--complock`, and `--remove`, also unmount the paks.
`--remove` strips all tuner changes. The script saves the unmarked
configuration alongside the original as `gameinfo.gi.stock`. By hand, all
modes accept an optional final path to `gameinfo.gi` for nonstandard Steam
libraries.

The paks go to `game/citadel/deadlock-cpu-tune/` as `pak01_dir.vpk` onwards,
the 11-effect pack first, so its files win. `.sha256` lists them; if a listed
file changed, the tuner refuses to touch the directory.

### What the engine actually does

Deadlock client 6913, source revision 11337474, Win64. The earlier Competitive
replay sample entering combat attributed 27.9% of main-thread cycles to
`client.dll`, 16.0% to `scenesystem.dll` and 7.8% to `particles.dll`. On the
three sampled workers the shares were 12.2%, 26.0% and 16.3%. These are
execution samples, not the L3-miss shares below or a profile of the single
ult frame. The following addresses are DLL-relative for this build only.

| Setting | Compiled default → trial | Evidence and tradeoff |
|---|---|---|
| `r_particle_batch_in_fullsort` | `false` → `1` | `particles.dll+0x42630` removes one exclusion from collection batching in sorted passes. Valve already sets `r_particle_batch_collections 1`. Renderer eligibility checks remain. Check overlapping transparent effects for ordering errors. |
| `sc_allow_dithered_lod` | `true` → `false` | `scenesystem.dll+0x45990` and `+0xf7c10` can select two adjacent detail levels during a transition. Disabling the blend can make model changes more abrupt. |
| `r_citadel_drop_shadow_update_frequency` | `1` → `3` | `client.dll+0x637d80` masks the frame and shadow slot indices. Eligible cached updates use four slots instead of two; per-object limits and uncached updates still apply. Watch for lagging shadows. |
| `r_particle_min_timestep` | `0` → `0.020` | `particles.dll+0x474f0` takes the larger of the global and authored minimum steps. At most about 50 simulation steps/s for the normal small-delta path. Interpolation needs extra state; child traversal and bounds updates still run. This targets sustained work, not the initial cost of spawning an ult. |

The first two and the timestep are developer-only, not ordinary F7
commands. `engine2.dll` passes the `ConVars` block to the registry;
`tier0.dll+0x78270` checks the gameinfo override restriction separately.
None of the four are marked `gameinfo_cannot_override` in the
[ConVar reference](https://github.com/Sqooky/Sqooky-configs-or-Optimizationlock/blob/235825230e0d1a2402fc4ce26ca2de7af5a38c0e/convars.txt).
Static analysis doesn't verify the values in a running match or prove an FPS gain.

Other paths checked:

- `client.dll+0xc8ae70` already reads Competitive's
  `r_strip_invisible_during_sceneobject_update`. The parallel status-effect
  gather at `+0x13c0560` requires at least 1,001 entries and its setting is
  server-replicated. It is not a client tuning option.
- `scenesystem.dll+0x44250` already enables indirect draw compaction on
  supported hardware by default. The global fade-distance override is
  cheat-protected and cannot be set by gameinfo.
- `particles.dll+0x38b80` follows authored fallback links and checks child
  detail levels. Of 11,070 `particles/abilities/*.vpcf_c` definitions
  (including subdirectories), only 7 contained `m_hFallback`, 5 contained
  `m_flMinimumTimeStep`, and none contained `m_nDetailLevel` in their compiled
  KV3 string tables. These are asset counts, not usage frequencies. More
  aggressive fallback thresholds cannot create missing replacements.

### Comparing the profiles

Keep Lab, both warmers **off**, camera, speed, graphics and power unchanged.
Use the [fight replay procedure](#four-way-replay-benchmark) once per launch.
For example, with the game closed:

```sh
deadlock-cpu-tune --performance
python3 pkgs/proton-ge-deadlock-lab/replay.py ~/.cache/deadlock-profiles/performance off
```

`off` means no Wine warmer, **not** stock game settings. Use separate fresh
directories for `competitive`, `performance` and `performance-plus` because
the recorder doesn't detect the profile. Run those three in order, then in
reverse, relaunching each time. Compare the per-profile FPS range, 1% low,
p99 and main-thread instructions/frame. Check ability cues around 31:42.
Keep Competitive if gains do not repeat or visual clarity suffers.

### Profile replay results

16 December, Lab with both warmers off, one launch per run, 31:35–31:45. The
Competitive rows are the `off` runs from the
[data warmer comparison](#fight-replay-results-0005).

| Start | Profile | FPS | 1% low | p99 | Worst frame | Frames >20 ms | Main-thread instructions/frame |
|---|---|---:|---:|---:|---:|---:|---:|
| 20:49:59 | Competitive | 71.62 | 50.52 | 17.72 ms | 31.74 ms | 1 | 46.1M |
| 21:08:40 | Competitive | 69.41 | 44.98 | 18.18 ms | 38.51 ms | 2 | 46.9M |
| 21:55:09 | Performance | 72.64 | 45.07 | 19.30 ms | 32.47 ms | 5 | 45.9M |
| 22:01:19 | Performance+ | 71.65 | 50.26 | 18.08 ms | 24.91 ms | 3 | 46.0M |
| 22:03:39 | Performance+ | 69.74 | 47.20 | 19.11 ms | 25.10 ms | 5 | 47.3M |

All five runs fall within 69.4–72.6 FPS and main-thread instructions per frame
did not change, so the four experimental settings don't measurably reduce the
main thread's work. Both Performance+ runs had the lowest worst frame, about
25 ms, but more frames over 20 ms than Competitive. Keep Performance+ only if
effects, model detail changes and drop shadows look right; otherwise use
`--competitive`.

### Where a fight frame goes

From the Competitive capture entering combat: 7 s before the fight (107.4 FPS)
and 4 s into it (80.75 FPS). The main thread ran 3.9–4.0 billion cycles a
second in both, so FPS follows its cycles per frame. Millions of cycles per
frame:

| Module | Main, before | Main, fight | 3 workers, before | 3 workers, fight |
|---|---:|---:|---:|---:|
| `client.dll` | 11.56 | 13.70 | 10.19 | 11.11 |
| `scenesystem.dll` | 5.64 | 8.20 | 18.02 | 23.90 |
| `panorama.dll` | 3.43 | 4.35 | 2.65 | 3.25 |
| `rendersystemvulkan.dll` | 2.48 | 4.00 | 6.73 | 11.73 |
| `particles.dll` | 2.24 | 3.71 | 9.21 | 14.26 |
| `tier0.dll` | 2.46 | 3.39 | 5.79 | 7.84 |
| `vphysics2.dll` | 1.95 | 2.99 | 2.71 | 3.48 |
| `materialsystem2.dll` | 1.85 | 2.70 | 5.02 | 8.33 |
| `soundsystem.dll` | 0.92 | 1.81 | 1.57 | 2.15 |
| All modules | 36.44 | 49.22 | 65.04 | 89.81 |

In the L3-miss captures of the same build, `client.dll` takes about 42% of
the main thread's L3-missing loads and `scenesystem.dll` about 10%. The
client's share is spread over per-entity work:

| `client.dll` | Client main-thread L3 misses | What |
|---|---:|---|
| `+0x13da670` | 9.1% | Status-effect priority scan in `CModifierGameSystem::PreRenderParallelWithServer` (`+0x13c0560`). Once per rendered frame (75–93 passes/s) for 52–61 µs: a steady cost, not the hitch. Its cache at `+0x3fdc` is invalidated from `+0x13d0300`, `+0x13e4770`, `+0x13f8c20` and `+0x13f9520`. |
| `+0xab60e0`, `+0xab2dd0`, `+0xab7200`, `+0xab5f00` | 6.2% | Shared helpers with 53–840 callers. |
| `+0xc89990` | 5.4% | Scene-object update for `CRenderGameSystem::OnClientPreOutputParallelWithServer`, via `+0xc8ae70`. Also 15.7% of the workers' client misses. |
| `+0x2609c50` | 3.8% | AVX `memcpy`, 3,349 callers. |
| `+0x21ca330` | 3.2% | `CEntitySystem` virtual call per entity, at the 64/s tick rate. |
| `+0x1820430`, `+0x18161c0` | 2.9% | `CGameSceneNode` and `CSkeletonInstance` transforms. |
| `+0xc28a00`, `+0x65ea00` | 2.8% | Decals and the drop-shadow decal. |
| `+0x1953cb0`, `+0x1953f80` | 2.0% | Interpolation restore (`RestoreLastSimulationValues`). |
| `+0xac0680` | 1.4% | `C_EnvCombinedLightProbeVolume`. |

`scenesystem.dll` repeats work. By share of its main-thread L3 misses:
- `+0xf4150` (24%), the `Thread_CullView` loop, reads each object's `+0xc0` and
  its visibility byte at `+0x444` plus the view index, once per view.
- `+0x370a0` (11%) walks the layer-mask chain.
- `+0x3cd30` (6%): `CAggregateSceneObjectDesc` copies the 0x38-byte entries at
  `+0x170` into new 48-byte slots from `+0xf0c40` every frame, because
  `OnBeginRenderingFrame` (`+0x480c0`, `+0x48f20`) resets `+0x214` to −1. That
  recopies mostly unchanged data: an estimated 1,170–1,300 L3 misses per frame.
- Also `+0x40a00` (`GpuCullPrimitivesInView`), `+0x427e0`, `+0x7efa0`,
  `+0x1d46d0` (`CLightBinnerGPU`) and `+0xf7c10` (draw list and LOD).

No setting reaches these paths. Fewer objects (Balanced) and fewer shadow views
(shadow quality 0 in `video.txt`) already apply.

Other settings checked against them:

| Setting | Flags, default | Finding |
|---|---|---|
| `r_ui_update_parallel_with_server` | developer, `false` | Moves the Panorama update from `client.dll+0xc68b50` to `+0xc68ff0`. Online, `engine2.dll+0x227600` dispatches ClientPreOutput (`+0x22e9d0`) and then ClientPreOutputParallelWithServer (`+0x22eb90`) on the main thread; only a local server's tick runs alongside the second. No gain in matches. |
| `cl_async_restore_server_authoritative_state` | developer, `false` | `client.dll+0x199baa0` queues the restore as a thread-pool job. The restore is about 2% of client main-thread misses, and Valve leaves the job path off. |
| `panorama_worldpanel_update_culling` | developer, `false` | `client.dll+0xa01900` stops rendering in-world panel textures (`+0x9e2a90`) past 1000 units or below a size threshold. Under 0.5% of client misses. |
| `sc_screen_size_lod_scale_override` | developer, `-1` | Replaces the view's LOD scale in `scenesystem.dll+0xf7c10`. Selection (`+0x4dafd0`) is 0.2% of scene misses, and only 121 of 6,634 models have switch distances, mostly heroes and NPCs. At most a GPU saving; the GPU is under half busy. |
| `cl_modifier_value_cache_enabled` | developer, `false` | Gates `client.dll+0x13da320` and `+0x13fb8f0`, not the scan at `+0x13da670`. |
| `cl_ragdoll_limit` | archive, 20 | `CRagdollLRURetirement` (`client.dll+0x19dd1a0`) uses the smaller of it and the replicated `g_ragdoll_maxcount`, 5. |
| `r_distancefield_enable` | developer, `true` | Shader quality 0 already turns distance fields off (`client.dll+0x663820`). |

Marked `gameinfo_cannot_override`, so gameinfo can't set them:
`r_citadel_gpu_culling_shadows`, `r_citadel_snow`, `sc_fog_cull` and
`sc_force_lod_level`. Replicated, so a server can override them in matches:
`cl_modifier_parallel_gather_status_effect_updates`,
`cl_skip_hierarchy_update_for_unchanged_entities`,
`cl_modifier_value_cache_validate_interval`,
`skeleton_instance_lod_optimization`, `animgraph2_enable_parallel_update`,
`citadel_stat_generation_gating`, `r_decals`, `snd_occlusion_rays` and
`snd_occlusion_bounces`. CompLock's optional Ragdolls off sets the cheat-only
`cl_disable_ragdolls` from gameinfo, so the cheat flag alone may not block an
override. Already on: `cl_interp_parallel 1` and `iv_parallel_restore 1`
(Valve's values), and the CPU profile's `r_particle_max_detail_level 0` and
`r_limit_particle_job_duration true`.

To attribute a live fight without relaunching, `cl_ticktiming print detail` is
a release console command ("Print timing stats now, or set report interval").
`vprof_on`, `vprof_generate_report` and `engine_frametime_print_report` are
registered without the release flag.

### Mod packs

The profiles change ConVars and replace 11 effects. HoppCX's
[CompLock](https://deadlockconfig.com/docs/guide/) also replaces assets. Its
[benchmark](https://deadlockconfig.com/docs/benchmarks/) is CPU-bound on a
Ryzen 7 9800X3D (Linux, Vulkan, build 6861, five 6v6 fights of a replay): the
whole pack gives +61.2% average FPS and +56.5% 1% low over the stock game.
Asset parts, each measured alone on top of CompLock's `gameinfo.gi` and HUD++
(HUD++ itself against the stock HUD):

| Part | Average FPS | 1% low | Change |
|---|---:|---:|---|
| Sound stack update cap | +9.7% | +11.1% | Spatial audio for each active sound updates every 15–17 ms instead of every frame. |
| Particle Pruning, reduced tracers | +9.3% | +6.3% | Effects keep shapes and warnings but lose glow, smoke and sparks; fainter tracers, no impacts or blood. |
| Particle Pruning, stock tracers | +7.7% | +5.1% | The same with stock tracers and hit effects. |
| HUD++ | +7.9% | +8.1% | Replaces the stock Panorama HUD. |
| Cloth simulation off | +2.8% | +3.4% | Removes cloth from 17 heroes. |

In the fight capture above, `soundsystem.dll` doubles on the main thread
(0.92M → 1.81M cycles per frame) and Panorama takes 4.35M. None of this is
measured on horizon. CompLock ships a complete `gameinfo.gi` with about 260
ConVars (ragdolls off is an option), which would replace this tuner's blocks
rather than stack with them, so only its paks are used here.

`--complock` mounts two of them, pinned in `pkgs/complock-paks/`: Particle
Pruning with stock tracers and hit effects (CompLock's 23 November build) and
the sound stack update cap (8 November). Compiled resources keep their
source's edit info in a RED2 block, and CompLock rewrites only the data, so a
file whose block differs from the installed game's copy was built from an
older source and would undo the game's change. `deadlock-pak-filter`
(`assets/scripts/deadlock-pak-filter.py`) leaves those out at every launch,
along with files the game no longer has. On build 6913 it keeps 6,338 of the
6,383 particle files. It drops 9 that changed since and 36 the game no longer
has. The changed ones are the melee parry, five hideout effects, a dev ember
and three neutral projectile effects. The sound stack file is current. When
the list of changed files changes, a notification gives the count; then update
the pins as described in `pkgs/complock-paks/default.nix`.

For scale, the same benchmark runs the stock game at 315 average and 151 1% low
FPS on the 9800X3D. Competitive runs 69–72 and 45–51 in this replay's fight
window. Different replays, so only the order of magnitude carries over.

## Frame generation (Smooth Motion)

Deadlock itself offers only DLSS and FSR 3 upscaling, no frame generation.
NVIDIA's driver (620.73.04 here; RTX 40 series and newer) can add it to any
Vulkan game: `NVPRESENT_ENABLE_SMOOTH_MOTION=1` in the launch options enables
the implicit `VK_LAYER_NV_present` layer, which inserts one generated frame
between every two rendered ones.

It doubles the frames shown, not the frames the game simulates, and it adds
latency. A generated frame needs the next rendered frame first, so every
rendered frame reaches the screen about half a frame interval later, plus the
generation time: roughly 5–10 ms at 70–107 rendered FPS. Input is still read
once per rendered frame. Deadlock's Vulkan renderer calls `VK_NV_low_latency2`
(Reflex) itself and the Lab's winevulkan passes it through, so the in-game low
latency setting needs no extra layer.

Not tried on horizon yet. If nothing changes, check that the layer loads with
`NVPRESENT_LOG_LEVEL=4` (stderr, or a file named by `NVPRESENT_LOG_FILE`) and
`VK_LOADER_DEBUG=layer`. The layer presents from an async compute queue, which
can break overlays; `NVPRESENT_QUEUE_FAMILY=1` uses a graphics queue at some
cost. Leave it off for replay benchmarks, which compare rendered frames.

## Huge-page promotion

On horizon, `gamemoderun` also starts `game-thp-collapse.service` with either
Proton build. Every 30 seconds it samples each qualifying Steam process's main
thread for two seconds. It prioritizes memory where loads missed the translation
cache, attempting up to 64 eligible 2 MiB regions per process. If sampling is
unavailable or no sampled region qualifies, the original largest-gap order and
shared 1 GiB pass budget apply. No game memory contents are read.

Check `journalctl -u game-thp-collapse.service -b` for `hot-first` or `gap order`.
The sampled count is how many attempted regions appeared in the samples, not
how many promotions succeeded. For a baseline, set
`rockcfg.gaming.thpCollapse.hotFirst = false;` and rebuild. Compare replays
at the same time after launch, with the code warmer off in both runs.

Live on the fight replay's main thread with the code warmer off, before and
after hot-first:
- L3-missing loads on 2 MiB pages: 66.4% → 89.5%.
- Cycles with a demand-load page walk active: 4.31% → 2.10%; 4 KiB page walks
  per 1000 instructions −66%.
- Load stalls (about 59% of cycles) and IPC (about 0.84) did not change: the
  misses still go to RAM, but now from 2 MiB pages, which the
  [data warmer](#data-warmer-patch-0005-off-by-default) needs.

The sampler requests each sample's page size, which stops the kernel from
batching precise samples on the game's main thread during its 2 s window:
about 1000 samples a second get through. A synthetic sampling
`MEM_LOAD_RETIRED.L3_MISS` every 241 loads got 1054 samples/s with the page
size and 27,676/s without.

## What a Proton patch can do here

- The fight dips are engine work on the main thread: at the 68.8 FPS dip in
  replay 31:35–31:45 it ran 45.5M instructions per frame against 25.4M in a
  light scene, with the GPU 43% busy and the main thread waiting for a CPU only
  0.1–1.0 ms per frame. Wine itself is about 1.5% of the CPU time.
- What Wine can still trim is the cost of threads going to sleep and waking up.
  A scan of the imports of the 88 game binaries: about 60 modules use SRW locks
  with `SleepConditionVariableSRW`/`WakeAllConditionVariable`; `tier0.dll`, the
  engine's threading, uses `WaitOnAddress`/`WakeByAddress*` and
  `Sleep`/`SleepEx`; `client.dll` and `server.dll` call `SetHandleInformation`.
  Wine builds condition variables and SRW lock waits on `RtlWaitOnAddress`, so
  its futex queue is on all of these paths.
- Expect a small difference in game, possibly inside run-to-run noise.
- That engine work stalls on memory, and 27% of the main thread's slots wait
  for code. Proton can't change what the engine runs, but it can change where
  its code and data come from: see [Code warmer](#code-warmer-patch-0004-off-by-default)
  and [Data warmer](#data-warmer-patch-0005-off-by-default).

## Patches (`pkgs/proton-ge-deadlock-lab/patches/`)

| Patch | Change | Why |
|---|---|---|
| `0001` event pool flags | `NtSetInformationObject()` rejects handles parked in BP602's event pool and takes the handle out of the pool before changing its flags. | Correctness. With both flags in the mask, `SetHandleInformation` skips the query that already did this. `CloseHandle` then "closed" a handle protected from closing, and the next `CreateEvent` could return an inheritable handle. The release fails both probe checks for it. |
| `0002` futex queue | Port of WineHQ MR 10829 (Marc-Aurel Zent) onto BP602's queues: the queue lock is released with a plain release store, and waiters leave a contended lock to wakers. After 64 pauses a spinner yields its time slice, as in CachyOS's version. | The lock is on every `WaitOnAddress`, condition-variable and SRW wait and wake. Wakers hand the CPU to threads that already wait. With the game pinned to four cores, a lock holder can be preempted. |
| `0003` `NtDelayExecution` | Upstream Wine 48d67d33 (Sky Leite): no yield before a nonzero sleep (`Sleep(0)` still yields), `nanosleep` instead of a `select` loop. | The yield cost three system calls per `Sleep(n)`. On a busy core it let another thread run a whole slice before the sleep started. GE's 0163 kept it for Arknights: Endfield, which is irrelevant to this tool. |
| `0004` code warmer | New `dlls/ntdll/unix/codewarm.c`, started before the main thread runs Windows code, only if `WINE_CODE_WARM` names the executable. | The main thread waits for code from beyond its L2. See [Code warmer](#code-warmer-patch-0004-off-by-default). |
| `0005` data warmer | `codewarm.c` gains a second mode, started only if `WINE_DATA_WARM` names the executable: the E-clusters prefetch the main thread's most-missed data lines that sit on 2 MiB pages. | Loads stall 59% of the main thread's cycles and about half of its off-core reads come from RAM; 3–6 MiB of lines take a third to half of its L3 misses. See [Data warmer](#data-warmer-patch-0005-off-by-default). |

Tried and left out:

| Change | Result |
|---|---|
| 64-byte in-process sync cache entries (Wine-NSPA) | Event ping-pong between two threads using neighbouring events got 3.4% slower, with all 10 rounds slower. No gain anywhere. |
| 64-byte thread alert entries | No measurable effect. The same mechanism as above applies to `WaitOnAddress` pairs. |
| Lock-free event pool (no signal-mask calls) | Would save about 4 system calls per create+close, which takes 770 ns. The engine creates few events, so the gain doesn't justify the re-entrancy risk. |
| Wine Vulkan MR !12132 | −0.1% upstream. |
| lsteamclient environment-sync skip | Already in BP602. |
| X11 `get_window_tree` change | Unproven. |
| Higher thread priorities | Needs RLIMIT_NICE, which is 0 for Steam. That is a system change, not Proton. |

## Code warmer (patch 0004, off by default)

In the fight replay the main thread's top-down profile is 43% of slots waiting
on data, 27% waiting on code fetch, and 9% retiring. It misses its L2 on 10.7
instruction fetches per 1000 instructions, and in 26% of cycles it has code
reads outstanding beyond the L2. The hot code doesn't fit the P-core's 3 MB
L2: `client.dll` and `server.dll` alone have 80 MiB of code.

Next to the P-cores (CPUs 0–3) are two 4-core E-clusters (4–7, 8–11). Each has a
4 MB L2, and all share the 18 MB L3. A P-core gets a line from an E-cluster's
L2 faster than from L3:

| Line was in | Data load | Code fetch |
|---|---:|---:|
| the P-core's own L2 | 2.9 ns | 14.8 ns |
| another P-core's L2 | 26.6 ns | 38.0 ns |
| an E-cluster's L2 | 32–33 ns | 41–42 ns |
| L3 | 49.0 ns | 60.2 ns |
| RAM | 118 ns | 129 ns |
| an LP-E core's L2 (12–15, outside the L3) | 171 ns | 129 ns |

Measured on P-core 2 with dependent chains, one line per 4 KiB page, so the
core's own prefetchers can't help. Sequential code from RAM costs about 17 ns
per line.

Patch 0004 tries to get more of those fetches served by the E-clusters.
`prefetcht1` is a hint, not a guarantee of residency. No game files or
instructions are modified.
- A sampler collects user-mode `FRONTEND_RETIRED.L2_MISS` samples from the main thread through `perf_event_open`. It counts samples by aligned block and halves every count each 30 s.
- Once a second each cluster gets a share of the hottest blocks, up to a budget (default 3 MiB per cluster). The worker prefetches each 64-byte line, sleeping 200 µs between passes. It hands back its previous list only between passes; a preempted worker delays publication rather than letting the sampler overwrite a list still in use.
- The sample period starts at 101 and doubles whenever there are more than 40 000 samples a second.
- The workers are Linux pthreads named `wine-codewarm`. The sampler changes its name to `wine-cw-256`, `wine-cw-512` or `wine-cw-1024` after it receives samples. Memory includes a 12 MiB table, a 256 KiB sample ring and two reusable lists per cluster.

### Measured and left out

A native synthetic main thread: 28 000 functions of 256 bytes (6.8 MiB of hot
code) at random places in 120 MiB, called in a fixed order every frame on
P-core 2. Each starts with a RAM miss into a 256 MiB pointer chase that also
keeps flushing the L3. 46% of its slots wait on code fetch, more than the
game's 27%.

| Variant | Frame time |
|---|---:|
| E-cores re-read exactly the hot code | −26% |
| E-cores re-read as much unrelated code (control) | −2% |
| The main thread prefetches the next 500 functions' code ahead of time | −19% |
| Hot set learned from samples, read with `process_vm_readv` | −11.5% |
| Hot set learned from samples, `prefetcht1`, no pauses | −21% |
| The same with 20–300 µs pauses between passes | −19% to −20% |
| The same with 1 ms pauses | −14% |

- Prefetching ahead needs to know what runs next. Only the game knows that, and Proton has no hook in the frame loop.
- `process_vm_readv` reads safely through the kernel, but pins a page for every read. That bookkeeping evicts the warmed code from the cluster's L2.
- Longer pauses can let a cluster enter C6S (300 µs exit latency) and flush its L2. At 200 µs each warmer used about 9% of one core in the synthetic.
- With less code pressure (13% of slots on fetch), the exact hot set gained 7.5% and the control 2.6%.
- Data prefetch was rejected at first: the main thread's L3 misses spread over 141 668 lines and the hottest 1000 took only 2.9% of them. Ranking more lines later showed that 3–6 MiB take a third to half of the misses: see [Data warmer](#data-warmer-patch-0005-off-by-default).
- Hardware prefetcher MSR settings made the game slower. This CPU has no cache allocation (CAT). Code address translation is about 1% of cycles, so huge pages for code can't help.

### Results in Wine

`pkgs/proton-ge-deadlock-lab/codewarm-bench.c` is the synthetic as a Win64
program. Lab tool, headless, two interleaved rounds, median of the last 1000
of 3000 frames:

| Round | Off | `WINE_CODE_WARM=codewarm-bench.exe@4-7,8-11` | Change |
|---|---:|---:|---:|
| 1 | 5.373 ms | 4.327 ms | −19.5% |
| 2 | 5.352 ms | 4.435 ms | −17.1% |

Three earlier pairs, before the log reported CPU use: −19.4%, −19.7% and −18.9%.
The warmer reached its budget within 10 s:

```
codewarm:287731: 10 s: 198104 samples (period 101, 0 lost, 64 throttled, 0 dropped), 27285 blocks seen, 24576 warmed; CPU: warmers 9.3% 9.3%, sampler 0.9%
```

The synthetic is built to stall on code. Even at 256 B, its 6.8 MiB of hot
functions exceed the 6 MiB budget; larger blocks may also fetch unused lines
between those functions. It is not a prediction of the best setting in game.

### What the replay showed

With the original 256 B warmer running, moving the workers between E and LP-E
cores tested **placement, not on vs off**. Across 12 E/LP-E/LP-E/E groups
(0.8 s per window after 0.25 s settling), main-thread code-read occupancy
divided by requests averaged 308 vs 326 cycles and IPC 0.822 vs 0.816.
There was no clear instruction-throughput gain and no frame timing in this
test. A separate 18-group pass measured 48.5% vs 48.2% memory-bound slots.

Re-binning 84,468 instruction samples from 10 s with the warmer on:

| Aligned block | Distinct sampled blocks | Span of those blocks | Samples in the hottest 6 MiB |
|---|---:|---:|---:|
| 256 B | 10,852 | 2.65 MiB | 100% |
| 512 B | 9,048 | 4.42 MiB | 100% |
| 1024 B | 7,382 | 7.21 MiB | 98.5% |

This counts the same samples used to select the blocks. It measures neither
the whole working set nor coverage of future misses.

An earlier replay with presentation timestamps had 98 focused 490–550 ms
windows with at least 98% counter coverage. Means for the 24 slowest and 24
fastest windows by FPS (different scenes, not a treatment comparison):

| Windows | FPS | Main-thread M instructions/frame | Retired L3-missing loads/frame | L3-missing loads/k instructions |
|---|---:|---:|---:|---:|
| Slowest | 73.2 | 44.8 | 76,041 | 1.70 |
| Fastest | 123.9 | 23.7 | 47,705 | 2.03 |

The slow windows had more load misses **per frame** but fewer per instruction.
The engine ran much more work per frame. A missing L3 load need not go to
DRAM. Compare load/store stalls and instructions per frame on the same scene
before attributing a dip to memory latency or trying to prefetch data.

### Trying the warmer

Lab tool only. Add the variable in front of the launch options:

```
WINE_CODE_WARM=deadlock.exe@4-7,8-11 WINE_QPC_TSC_UNORDERED=1 gamemoderun nvidia-offload %command% -vulkan
```

The format is `<exe>@<clusters>`. The exe name is compared case-insensitively
with the main executable's file name, so Proton's and Wine's helper processes
never start a warmer. Each cluster is a CPU range that shares an L2, optionally
with a budget in KiB, e.g. `4-7:2048,8-11:2048`. `WINE_CODE_WARM_BLOCK`
accepts `256` (default), `512` or `1024` bytes. The default two-cluster budget
stays at 6 MiB: 24,576, 12,288 or 6,144 blocks total, respectively. An invalid
size disables warming; a size alone never enables it.

For diagnostics only, add `PROTON_LOG=1 WINEDEBUG=-all WINE_CODE_WARM_LOG=1`.
Look for `codewarm:` lines in `~/steam-1422450.log` (startup, then every
10 s). A `perf_event_open` failure can mean a permission, sandbox or PMU
restriction. Remove the logging flags for comparisons.

Risks:
- VAC compatibility has not been established. Do not assume replays or bot matches are exempt. Leave the experiment off if unsure.
- The workers compete with engine jobs for E-core time and L2 capacity.
- Power on battery or at the power limit: about a fifth of one E-core, not measured in watts.

To turn it off, remove both `WINE_CODE_WARM` and `WINE_CODE_WARM_BLOCK`.

### Four-way replay benchmark

Activate the updated Lab build and restart Steam as in [Trying it in game](#trying-it-in-game).
Use a fresh directory per build, replay, camera and settings. From the repo:

```sh
bench=pkgs/proton-ge-deadlock-lab/replay.py
fight=~/.cache/deadlock-fight
python3 "$bench" "$fight" off 256 512 1024
python3 "$bench" "$fight" 1024 512 256 off  # second pass, reverse order
python3 "$bench" "$fight"                    # compare saved runs only
```

1. For each mode, copy the printed launch options into Steam. **Quit Deadlock
   and launch again for every run**, including off. Keep Lab, Vulkan, Wayland,
   camera, speed, graphics, power profile and charger unchanged. Off omits the
   sampler and workers entirely. The script doesn't start or control the game.
2. Play from 31:00 at 1×. At **31:30** tap **Left Shift+F2** once in the game
   ([MangoHud](https://github.com/flightlessmango/MangoHud/tree/v0.8.4#fps-logging)
   logging). Stay focused through 31:46. The HUD is hidden. Logging stops
   automatically. The trigger is manual; the tool cannot read the replay clock.
3. Check the terminal before the next launch. Before the first capture the
   script refuses a running Steam that still has an older Lab tool. It then
   follows the new per-present CSV, checks which process owns it, the Lab
   library, launch variables, worker affinities and sampler mode. It counts
   user-space events on `MainThrd` between the first presents at or after +5
   and +15 seconds. Allow a few ms for CSV polling. It rejects partial traces,
   misaligned windows, a main thread that spent more than 2% of the window
   off the P-cores, and counter groups that ran for less than half of it. Run
   as your own user on horizon. If interrupted, restart the command with just
   the remaining modes.

   P-core time comes from a pinned `REF_CYCLES` event alone on fixed counter
   2. The NMI watchdog permanently takes one P-core counter, so the group and
   the data warmer's two sampling events don't fit together: dropping any one
   of the group's eight general events made room in the harness. With the
   data warmer the group ran 2/3 of the time; game-thp-collapse's 2 s sampling
   can do the same next to the code warmer. The `.replay.json` keeps
   `running_ns`/`enabled_ns`, and `Mins/f` is scaled to the window; the other
   metrics are ratios within the group.
4. Keep the raw CSV and adjacent `.replay.json` with timings and counters.
   Compare per-run medians, not pooled frames. FPS is frames per summed
   interval; 1% low is 1000 divided by the mean of the slowest 1% of frame
   times in ms (round count up). p99 uses nearest rank in ms. These are app
   presents, not display scanout. Look for a repeatable gain outside the
   off-run spread without worse p99, not just better CPU counters.

`Mins/f` is main-thread millions of instructions per frame. `L2i/k`, `L2d/k`
and `L3/k` count L2 code misses, L2 demand data misses and retired loads
missing L3 per thousand instructions. `cyc/rd` is outstanding code-read
occupancy divided by requests. `fetch%` and `mem%` use top-down slots;
`load%`, `store%` and `walk%` use cycles (load stalls, store-buffer stalls,
active demand-load page walks). They are not additive.

Afterward restore the usual Steam launch options without MangoHud or warmer
variables. Leave the warmer opt-in unless the matched replays justify it.

Results with the 0004 build, one run per mode on 16 December, in the order
off, 256, 512, 1024:

| Mode | FPS | 1% low | p50 | p99 | IPC | Load stalls | L3-missing loads/k |
|---|---:|---:|---:|---:|---:|---:|---:|
| off | 71.38 | 47.27 | 13.94 ms | 18.16 ms | 0.853 | 59.1% | 1.75 |
| 256 | 67.96 | 51.47 | 14.64 ms | 18.51 ms | 0.827 | 58.7% | 1.80 |
| 512 | 70.54 | 49.22 | 14.08 ms | 18.75 ms | 0.837 | 58.5% | 1.69 |
| 1024 | 66.47 | 42.30 | 14.90 ms | 18.96 ms | 0.825 | 59.2% | 1.81 |

An earlier off run (16:37:32, 52 FPS) is excluded: the main thread ran on a
P-core for only 3.1 s of the 10 s window. No size beat off on FPS or p99, so
the code warmer stays off. The CSVs and `.replay.json` files are in
`~/.cache/deadlock-fight/`, the excluded run in its `excluded/` subdirectory,
so `replay.py ~/.cache/deadlock-fight` reproduces this table.

## Data warmer (patch 0005, off by default)

The main thread waits on data more than on code. In the fight replay its
loads stall 59% of its cycles and about 52% of its off-core demand reads come
from RAM (43% for the engine's workers). An L3-missing demand read is
outstanding in 54% of its cycles, about 2.7 at a time, for about 573 cycles
each. 92.4% of its L3 misses are in large anonymous mappings. By the module of
the loading instruction: `client.dll` 34%, `particles.dll` 15.4%,
`scenesystem.dll` 12.4%, `panorama.dll` 10.2%. The hardware prefetchers
already waste about 10 prefetches per 1000 instructions.

### Locality

Live `MEM_LOAD_RETIRED.L3_MISS` samples of the main thread (hot-first THP on,
code warmer off), split by time: 264,248 training samples over 155,119
distinct 64-byte lines, then 115,731 held-out samples.

| Hottest training lines | Held-out L3 misses on them |
|---|---:|
| 256 KiB | 5.95% |
| 1 MiB | 17.53% |
| 3 MiB | 34.17% |
| 6 MiB | 44.74% |

At 6 MiB they also take 43.5% of the held-out loads served from RAM and 27% of
the held-out loads slower than 256 cycles. They are rarely written: at most
1.25% were store targets of the main thread, and at most 16% were seen
modified in another core's cache (HITM).

### Replica

`datawarm-replica.c` replays the held-out misses natively, from
`datawarm-trace.bin.xz` (538 KB): 115,731 anonymized offsets plus the 1, 3
and 6 MiB training lists. The 256 hottest 2 MiB regions of the training window
keep their in-page layout; every other line gets its own 4 KiB page. The
memory is private and zero-filled. Each trial flushes every replayed and
listed line, lets one worker per E-cluster (CPUs 4 and 8) start on half of a
list, waits 3 ms, then times one replay pass on P-core 2. The decoy does the
same E-core work on an identical second copy that the replay never touches.
Seven modes in random order per round, 9 rounds; median paired change, rounds
that improved in parentheses:

| Pages, chains, list | `prefetcht1` vs off | vs decoy | RAM reads vs off | Worker CPU |
|---|---:|---:|---:|---:|
| 4 KiB, 1 chain, 6 MiB | −2.4% (6/9) | −3.4% (6/9) | −4.0% (7/9) | 5.8% |
| 2 MiB, 1 chain, 6 MiB | −15.3% (9/9) | −15.4% (9/9) | −21.3% (9/9) | 9.3% |
| 2 MiB, 3 chains, 3 MiB | −9.0% (7/9) | −7.8% (8/9) | −11.0% (9/9) | 5.2% |
| 2 MiB, 3 chains, 6 MiB | −14.6% (9/9) | −20.2% (9/9) | −21.6% (9/9) | 9.2% |

"3 chains" interleaves three independent dependent-load chains, close to the
main thread's 2.7 misses in flight. `prefetcht0` did about as well (−13.5% in
the last row). Ordinary loads did better (−23.5%) but can fault on game
memory, so they are out. On 4 KiB pages every scattered line costs an E-core a
page walk and the hints rarely arrive in time: data warming depends on
hot-first THP. A rerun of the last row with the committed source gave −14.3%
vs off and −12.0% vs decoy, both 9/9.

### How it works

- `WINE_DATA_WARM=<exe>@<clusters>` takes exactly two disjoint clusters with
  equal budgets of at most 3072 KiB, the default: `deadlock.exe@4-7,8-11`
  warms up to 6 MiB. It excludes `WINE_CODE_WARM`: with both set, one error
  line and neither starts.
- The sampler opens two precise, user-mode events on the main thread, which
  the kernel batches (large PEBS) into one 256 KiB ring:
  `MEM_LOAD_RETIRED.L3_MISS` every 241 loads and `MEM_LOAD_RETIRED.L2_MISS`
  every 482. Both periods double above 40,000 samples a second. A sample
  carries only the data address.
- A line not on the warm list counts its L3-miss samples. A listed line counts
  its L2-miss samples twice instead: once warmed, its loads stop missing L3,
  and with L3 misses alone the warmed lines looked colder, dropped out and came
  back (harness below). A line that starts hitting the P-core's own L2 fades
  out either way. Counts halve every 12 s.
- Once a second the sampler groups the counted lines by 2 MiB region, ranks
  the regions, and keeps up to 256 that one 2 MiB page maps entirely. It asks
  `PAGEMAP_SCAN` (a read-only page-table query, Linux 6.7 or later), at most
  1024 regions per refresh. It then takes the highest-count lines of those
  regions up to the budget and gives each cluster one half of the
  address-sorted list, so each cluster needs half of the translations.
- One worker per cluster (`wine-datawarm`) issues one `prefetcht1` per line
  and sleeps 200 µs between passes, with the code warmer's list handoff. The
  sampler thread is `wine-dw-idle` until it publishes a non-empty list, then
  `wine-dw-64`. Prefetches don't fault and sampled addresses are never
  dereferenced: nothing reads or writes game memory.
- Panther Lake P-cores (`pantherlake_hybrid`) only; elsewhere one error line.
  Memory: the 12 MiB line table, about 5.3 MiB of selection scratch, the ring
  and two 384 KiB address lists per cluster.

### Harness

`datawarm-harness.c` runs the patched `codewarm.c` natively (stub Wine
headers) on the replica's trace, on the main thread on P-core 2: the 512 MiB
of hot regions on 2 MiB pages, the rest on 4 KiB pages. Each pass flushes the
replayed lines, sleeps 3 ms, and times a 3-chain pass. The sampler learns from
the same accesses it is timed on, and 58,418 of the 83,939 replayed lines sit
on 2 MiB pages, so this tests the mechanism and its costs, not the in-game
gain. Median of per-second medians after 10 s, ns per access:

| Run | Off | `WINE_DATA_WARM=bench.exe@4-7,8-11` | Change |
|---|---:|---:|---:|
| 1 | 33.59 | 29.98 | −10.8% |
| 2 | 34.00 | 29.80 | −12.3% |

Those 58k lines fit the default 6 MiB. To make the budget bind as it will in
game, each cluster got 1 MiB (32,768 lines in all). Mean of steady-state
medians: seconds 31–60 of 60 s runs, and seconds 11–40 of four 40 s runs (two
off, two patch 0005):

| Selection (2 × 1 MiB) | Runs | ns per access | vs off |
|---|---:|---:|---:|
| Off | 6 | 34.10 (33.22–35.28) | |
| L3-miss samples only | 4 | 32.07 (31.87–32.51) | −6.0% |
| Learned for 20 s without warming, then frozen | 4 | 31.15 (30.84–31.50) | −8.7% |
| Patch 0005: warmed lines keep counting L2 misses | 4 | 31.62 (31.04–32.44) | −7.3% |

The L3-only selection was fastest in its first 12 s (31.0–31.8 in one run) and
lost about 1 ns over the minute as warmed lines dropped out. Patch 0005 held
its level in its quiet runs; at this budget most lines tie at one or two
samples, so the margin of the list still churns.

Sampling alone, with no sleep between passes so the kernel's PEBS drains land
in the timed work: about 25,700 samples a second cost 0.7–1.0% of the chase
time and 0.4–1.1% of the passes (3 pairs). A drain of a full PEBS buffer
(about 1000 records) runs in an NMI on the main thread's core; this kernel has
logged averages up to 304 µs ("perf: interrupt took too long").

The frozen and L3-only rows came from test builds (a `DW_FREEZE` knob and the
pre-retention sampler), not from the patch. Raw per-second outputs of all
harness runs above: `~/.cache/deadlock-lab-probe/datawarm/ab1` to `ab4`
(budgets and variants in the file names) and `ovh` (sampling alone).

### Measured and left out (data)

- Page size in every sample (`PERF_SAMPLE_DATA_PAGE_SIZE`): no batching, about
  1000 samples a second. The sampler checks regions with `PAGEMAP_SCAN`
  instead.
- Load latency to tell new misses from warmed hits with one event:
  `MEM_LOAD_RETIRED` samples report latency 0 on this CPU, and
  `MEM_TRANS_RETIRED.LOAD_LATENCY` (above 64 cycles) gave about 420 samples a
  second at period 241, too few to rank lines.
- L3-miss samples only: warmed lines drop out (harness table above).
- Ordinary loads from the E-cores: fastest in the replica, but they can fault
  on game memory.
- 4 KiB pages: −2.4% in the replica, within noise.

### Data warmer in Wine

Lab build with 0005, headless as in [Tests](#tests), NTsync:
- `probe.exe check` results are under [Tests](#tests).
- `datawarm-bench.exe` (the harness workload as a Win64 program), 40 s runs:
  off 32.86 and 33.48 ns per access, on 25.14 and 25.18 (−23.5%, −24.8%).
  Wine's whole allocation was on 2 MiB pages (AnonHugePages 595,968 kB of
  610,600 kB resident), so every replayed line qualified, unlike the game's
  mixed layout.
  Threads: main on CPU 2, `wine-datawarm` on 4–7 and on 8–11, `wine-dw-64` on
  4–7. The log at 30 s:

  ```
  datawarm:454974: 30 s: 1060553 samples (period 482, 0 lost, 210 throttled, 0 dropped), 82041 blocks seen, 79945 warmed in 256 huge regions (141349 L3-miss, 384570 warmed-line L2-miss samples); CPU: warmers 8.4% 8.4%, sampler 2.6%
  ```

  All throttle records came in the first 10 s.

### Trying the data warmer

Lab tool only, with hot-first THP running (it is on horizon). Launch options:

```
WINE_DATA_WARM=deadlock.exe@4-7,8-11 WINE_QPC_TSC_UNORDERED=1 gamemoderun nvidia-offload %command% -vulkan
```

Leave `WINE_CODE_WARM` out. For diagnostics only, add `PROTON_LOG=1
WINEDEBUG=-all WINE_DATA_WARM_LOG=1` and look for `datawarm:` lines in
`~/steam-1422450.log`. `huge regions` should approach 256 and `warmed` the
98,304-line budget. Few huge regions mean the hot data is still on 4 KiB pages
(check the THP service). A `perf_event_open` or `PAGEMAP_SCAN` error means a
permission, sandbox, PMU or kernel restriction.

To compare, use a new directory for this build and alternate the modes,
relaunching for every run as in [Four-way replay benchmark](#four-way-replay-benchmark):

```sh
python3 pkgs/proton-ge-deadlock-lab/replay.py ~/.cache/deadlock-data off data data off
```

`data` checks the launch variable, both `wine-datawarm` workers' affinities
and an active `wine-dw-64` sampler; `wine-dw-idle` fails the check because no
sampled line sat on a 2 MiB page. Keep the logging variables out of measured
runs. Look for a repeatable FPS gain outside the off-run spread without a
worse p99.

### Fight replay results (0005)

**Leave the data warmer off for play.** On 16 December neither data run
beat the faster off run, and both had worse 1% lows and p99 than either
off run. In capture order, 31:35–31:45:

| Start | Mode | FPS | 1% low | p99 | Frames >20 ms | L3-missing loads/k | PMU coverage |
|---|---|---:|---:|---:|---:|---:|---:|
| 20:49:59 | off | 71.62 | 50.52 | 17.72 ms | 1 | 1.655 | 100% |
| 21:04:03 | data | 68.88 | 37.29 | 19.76 ms | 6 | 1.619 | 63.4% |
| 21:05:56 | data | 69.90 | 39.86 | 19.71 ms | 6 | 1.546 | 66.8% |
| 21:08:40 | off | 69.41 | 44.98 | 18.18 ms | 2 | 1.731 | 100% |

Per-run medians: FPS −1.6% (ranges overlap), 1% low −19.2%, p99 +1.78 ms.
Main-thread L3 misses per thousand instructions fell 6.5%, but load stalls
barely changed (58.69% → 58.13% of cycles). Fetch latency rose from 17.45%
to 19.61% of slots and active load page walks from 3.55% to 5.24% of cycles.
Two runs per mode don't isolate the cause of the slow frames.

Both data runs spent 100% of measured on-CPU time on P-cores. Only the
counter group was multiplexed, not the frame logging. The benchmark competes
with the warmer for counters, so these runs measure the warmer under profiling.
To reproduce the medians, run `python3 pkgs/proton-ge-deadlock-lab/replay.py
~/.cache/deadlock-data`. Counts over 20 ms use the CSV rows with
`start_ns < elapsed <= end_ns` from each adjacent `.replay.json`.

Excluded: the 20:52:20 data capture was rejected before multiplexing was
allowed (CSV only: 69.96 FPS, 1% low 42.07, p99 17.78 ms). `old-lab/` holds
the earlier runs on 0004.

Risks:
- VAC compatibility has not been established, as for the code warmer.
- Sampling costs the main thread about 1% at the expected ~26,000 samples a
  second (6.5M L3-missing loads a second in the fight replay), in stalls of a
  few hundred µs when the kernel drains a full PEBS buffer. That can show in
  p99.
- Two workers at 6–9% of an E-core each and the sampler at 2–3% compete with
  engine jobs, add E-cluster L2 and RAM traffic, and draw power.
- During game-thp-collapse's 2 s sampling window every 30 s, its page-size
  samples stop the batching on the main thread, and the kernel throttles both
  samplers to about 1000 samples a second.
- Counts age in 12 s steps; a scene change takes tens of seconds to reach the
  list.

To turn it off, remove `WINE_DATA_WARM`.

### Files and reruns

In `pkgs/proton-ge-deadlock-lab/`:

| File | Contents |
|---|---|
| `patches/0005-ntdll-add-an-optional-data-warmer.patch` | The data warmer, on top of 0004's `codewarm.c`. |
| `datawarm-trace.bin.xz` | The anonymized trace and training lists; sha256 of the decompressed file `1998fc4f39bd5ae249f1b9d4bd793515d9108c3655f993f9b3222c3e3e721a44`. |
| `datawarm-replica.c` | The fixed-list replica with decoy. |
| `datawarm-harness.c`, `datawarm-harness.sh` | The native harness and its driver: extracts `codewarm.c` from 0004 and 0005 with `git apply`, adds stub headers, builds with the flake's gcc. |
| `datawarm-bench.c` | The harness workload as a Win64 program for Wine. |
| `replay.py` | In-game capture with the `data` mode. |

On an otherwise idle machine (CPU 2 replays, CPUs 4–11 warm):

```sh
pkgs/proton-ge-deadlock-lab/datawarm-harness.sh replica       # 63 trials, about 10 s
pkgs/proton-ge-deadlock-lab/datawarm-harness.sh ab 2 40       # off/on pairs, 6 MiB
pkgs/proton-ge-deadlock-lab/datawarm-harness.sh ab 2 60 1024  # budget binds
```

Outputs stay in `~/.cache/deadlock-lab-probe/datawarm/`. The harness reports
AnonHugePages at start; it retries with `MADV_COLLAPSE`, but on fragmented
memory fewer than 512 MiB of huge pages change the result.

## Build

`nix build .#proton-ge-deadlock-lab.steamcompattool` takes under a minute.
The sources are the inputs BP602's release was built from:

| Source | Revision | Hash |
|---|---|---|
| ValveSoftware/wine | `7f082c6bc0fefc57c20b6081f65046a22ee8441e` | `sha256-pyLIWXA+ADKWNI1B+Li+04J0GVxoyqcbileoudEffUc=` |
| wine-staging/wine-staging | `6cc805ea57132eeaf44764e9213823c9b8d0d300` | `sha256-Yhf0HjfrKxo/AY1jrK+iovwsx3hB/GZiWv2zeBGAels=` |
| GloriousEggroll/proton-ge-custom | `GE-Proton11-19` | `sha256-cnls9A6u9odxgCYPUH1sn9fRVxGi3sapfkYURGmQguk=` |
| BP602/proton-ge-deadlock | `5e52c3ceaba5d5bb3e5b6f69d49960f5332f6684` | `sha256-wr2Glg2Xbq4d0fmXZJkRims1Q6t1QgzrmDJ/Val514I=` |
| ValveSoftware/wine commit `e813ca57` (`.patch`, reverted) | — | `sha256-3IY6YCY4VXSWv2PVbB2bu/u0STZlL07MNvbdGVF8ZJ8=` |

The `ntdll` derivation:
1. Copies Wine, wine-staging and GE's `wineopenxr`, and reverts `e813ca57`.
2. Runs lines 1–15 and 155–1169 of GE's `patches/protonprep-valve-staging.sh`, which are its helpers and the Wine section.
3. Applies BP602's three Wine patches and the five above with `--fuzz=0`.
4. Regenerates with `autoreconf -f`, `tools/make_requests`, `make_vulkan` (with the bundled XML) and `tools/make_specfiles`.
5. Configures x86_64 only, with GE's flags and no hardening:

   ```
   -O2 -fwrapv -fno-strict-aliasing -ffunction-sections -fdata-sections -fno-omit-frame-pointer -mcmodel=small -march=nocona -mtune=core-avx2 -mfpmath=sse
   ```
6. Builds `dlls/ntdll/all` and drops the RUNPATH.

The result has the same exports and imports as the release's ntdll. Its newest glibc symbol is GLIBC_2.38; Steam Runtime 4 ships 2.41.

Wine finds wineserver, the other ntdll and its DLL directories from the real
paths of the running loader and of `ntdll.so`, and every process starts
through the 32-bit `ntdll.so`. The following are therefore real files; everything else links to the release:
- `files/bin`
- the loaders and both `ntdll.so` in `lib/wine/*-unix`
- the new `ntdll.dll`
- `share/default_pfx`. Its relative links must reach this `ntdll.dll`, which Proton copies into the prefix.

That adds 48 MB to the store. wineserver, the 32-bit ntdll and every other DLL are the release's.

## Tests

Standalone only: Deadlock and the Steam client were never started.
`pkgs/proton-ge-deadlock-lab/probe.c` is a Win64 console program with two modes:
- `check` runs 24 correctness checks:
  - `WaitOnAddress`: comparison widths, timeout, wake-one and wake-all counts, lost-wakeup detection on 100k and 8×20k round trips.
  - Events: ping-pong, reuse from the pool starting in the requested state, closed handles invalid, duplicates not reused, `SetHandleInformation` with one and with both flags.
  - Concurrency: job dispatch via `WaitOnAddress` and via condition variables, a 4×4 producer/consumer queue, an SRW shared/exclusive mix.
  - Delays: APCs only in alertable sleeps, and zero, relative and absolute `NtDelayExecution`.
- `bench` runs the microbenchmarks.

It ran in throwaway prefixes under `steam-run`, started from an empty
environment (no `DISPLAY`, `WAYLAND_DISPLAY`, `XDG_RUNTIME_DIR` or session
bus) with Wine's display and audio drivers disabled, on cores 0–3, with
Proton's sync variables (NTsync active).

| Tool | NTsync | fsync (`PROTON_NO_NTSYNC=1`) |
|---|---|---|
| GE-Proton-Deadlock | 22/24: both-flags `SetHandleInformation` checks fail | 24/24 |
| GE-Proton-Deadlock-Lab | 24/24 | 24/24 |

With patch 0004: 24/24 under NTsync and fsync with the warmer off, and with it
on (`WINE_CODE_WARM=probe.exe@4-7,8-11`). Also 24/24 with a different exe name
(nothing started) and with a malformed cluster list (one error line, nothing
started). The benchmarks below predate 0004. With the warmer off, the startup
hook returns before allocating buffers, opening counters or creating threads.

With patch 0005: 24/24 under NTsync and fsync with the data warmer off, on
(`WINE_DATA_WARM=probe.exe@4-7,8-11`, one start line), and for another exe
name (nothing started). One cluster, unequal budgets, both warmer variables,
or a malformed list each print one error line and start nothing; the checks
still pass. The code warmer's benchmark still gains: 5.434 → 4.495 ms
(−17.3%). For `datawarm-bench.exe` see [Data warmer in Wine](#data-warmer-in-wine).

Benchmarks: the two store packages, 12 interleaved rounds, medians (lower is
better). "Separated" means every Lab sample beat every GE-Proton-Deadlock sample.

| Benchmark | GE-Proton-Deadlock | Lab | Change | Note |
|---|---:|---:|---:|---|
| `WaitOnAddress`, value already differs (queue lock path) | 18.2 ns | 14.8 ns | −18.7% | separated |
| `Sleep(1)`, CPU shared with a busy thread, mean | 1613 µs | 1052 µs | −34.8% | separated |
| `Sleep(1)`, CPU shared with a busy thread, p99 | 2173 µs | 1053 µs | −51.6% | |
| `Sleep(1)`, idle, mean | 1066.6 µs | 1064.8 µs | −0.2% | |
| `WaitOnAddress` ping-pong, 1 pair | 2942 ns | 2170 ns | −26% | noisy (IQR 15–20%) |
| Condition variable ping-pong | 1015 ns | 758 ns | −25% | noisy (IQR 23–35%) |
| Job dispatch to 3 workers, `WaitOnAddress` | 6594 ns | 6669 ns | +1.1% | within noise (IQR 7–9%) |
| Job dispatch to 3 workers, condition variables | 6763 ns | 6701 ns | −0.9% | within noise |
| Event ping-pong, 1 pair | 4540 ns | 4549 ns | +0.2% | |
| SRW lock, 4 threads exclusive | 159.9 ns | 160.2 ns | +0.2% | |
| `CreateEvent` + `CloseHandle` | 770.8 ns | 771.0 ns | 0% | |
| `Sleep(0)` | 481.4 ns | 481.5 ns | 0% | |

To rerun (any tool; `steam-run` has a private `/tmp`, hence `$HOME`):

```sh
dir=~/.cache/deadlock-probe; mkdir -p $dir
mcf=$(nix build --no-link --print-out-paths --inputs-from . nixpkgs#pkgsCross.mingw-msvcrt-x86_64.windows.mcfgthreads)
for p in probe codewarm-bench datawarm-bench; do
  nix shell --inputs-from . nixpkgs#pkgsCross.mingw-msvcrt-x86_64.buildPackages.gcc --command \
    x86_64-w64-mingw32-gcc -O2 -Wall -Wextra -Werror -mclflushopt -static -L$mcf/lib -o $dir/$p.exe \
    pkgs/proton-ge-deadlock-lab/$p.c -lsynchronization
done
tool=$(nix build --no-link --print-out-paths .#proton-ge-deadlock-lab.steamcompattool)
env -i PATH=/run/current-system/sw/bin HOME=$dir steam-run env \
  WINEPREFIX=$dir/pfx-lab WINEDEBUG=-all \
  WINEDLLOVERRIDES='winemenubuilder.exe=d;mscoree=d;mshtml=d;winex11.drv=d;winewayland.drv=d;winepulse.drv=d;winealsa.drv=d' \
  WINENTSYNC=1 WINEESYNC=1 WINEFSYNC=1 WINE_QPC_TSC_UNORDERED=1 \
  taskset -c 0-3 $tool/files/bin/wine $dir/probe.exe check   # or: bench 400
```

For the release, use `.#proton-ge-deadlock.steamcompattool` and a separate
prefix. Interleave the tools across rounds; one bench run takes about 5 s.

For the warmer, run `$dir/codewarm-bench.exe 28000 4 3000 4 400` the same way:
once as is, then with `WINE_CODE_WARM=codewarm-bench.exe@4-7,8-11
WINE_CODE_WARM_LOG=1` and each `WINE_CODE_WARM_BLOCK` size. Keep the workload
at four lines per function for all sizes. One run takes about 20 s.

For the data warmer, decompress the trace next to the programs with
`xz -dc pkgs/proton-ge-deadlock-lab/datawarm-trace.bin.xz > $dir/trace.bin`
and run `$dir/datawarm-bench.exe $dir/trace.bin 40` the same way: once as is,
once with `WINE_DATA_WARM=datawarm-bench.exe@4-7,8-11 WINE_DATA_WARM_LOG=1`.
Read AnonHugePages of the running `datawarm-bench.` process from
`/proc/<pid>/smaps_rollup` outside Wine. One run takes about 45 s.

## Trying it in game

1. `sudo nixos-rebuild switch --flake .#horizon`, then quit Steam completely (Steam → Exit) and start it again. A running Steam keeps the compatibility tool paths it started with, so it would still launch the previous Lab build: on 16 December a data run got the 0004-only ntdll this way.
2. Deadlock → Properties → Compatibility → force a specific tool → GE-Proton-Deadlock-Lab. Keep the launch options.
3. Compare against GE-Proton-Deadlock in the replay at 31:35–31:45: average FPS, 1% low and P99 frame time. Alternate the tools, with 2–3 runs each.
4. Separately, compare the warmer settings on Lab only: [Four-way replay benchmark](#four-way-replay-benchmark) for the code warmer, [Trying the data warmer](#trying-the-data-warmer) for the data warmer.

Changing the tool makes Proton relink the prefix's builtin DLLs to the selected
tool on the next launch. Both tools use prefix version 11.0-100.

## Rollback

Select GE-Proton-Deadlock again. To remove the Lab tool, delete
`pkgs.proton-ge-deadlock-lab` from `extraCompatPackages` and rebuild.
