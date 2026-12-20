#!/usr/bin/env bash
# Applies a Deadlock settings profile to gameinfo.gi. Each profile builds on
# the previous one: CPU (no flag), Balanced, Competitive, Performance, Performance+.
#
#   deadlock-cpu-tune [PROFILE] [--complock] [path/to/gameinfo.gi]
#   deadlock-cpu-tune [PROFILE] [--complock] -- COMMAND...
#
# PROFILE is --balanced, --competitive, --performance, --performance-plus or
# --remove. --complock also mounts CompLock's Particle Pruning and sound stack
# update cap from COMPLOCK_DIR, without the files the installed game changed
# after CompLock built them.
#
# After --, this is a Steam launch wrapper: it applies the profile to the game
# that COMMAND starts, then runs COMMAND, even when applying failed (with a
# desktop notification; the log is ~/.local/state/deadlock-cpu-tune.log).
# Game updates and "Verify integrity of game files" restore the stock
# gameinfo.gi; without the wrapper, rerun this by hand after either.
#
# --remove strips the tuning and unmounts the paks. The stock file is kept
# next to it as gameinfo.gi.stock.
set -euo pipefail

mode=cpu
complock=false
launch=false
file=
while (($#)); do
  case $1 in
    --balanced|--competitive|--performance|--performance-plus|--remove) mode=${1#--} ;;
    --complock) complock=true ;;
    --) launch=true; shift; break ;;
    -*) echo "Unknown option: $1" >&2; exit 2 ;;
    *) file=$1 ;;
  esac
  shift
done

if "$launch"; then
  if (($# == 0)); then
    echo "Nothing to run after --" >&2
    exit 2
  fi
  # Steam's command line names the game's executable.
  if [[ -z $file ]]; then
    for arg; do
      if [[ $arg == */game/bin/win64/deadlock.exe ]]; then
        file=${arg%/bin/win64/deadlock.exe}/citadel/gameinfo.gi
        break
      fi
    done
  fi
  args=()
  if [[ $mode != cpu ]]; then args+=("--$mode"); fi
  if "$complock"; then args+=(--complock); fi
  if [[ -n $file ]]; then args+=("$file"); fi
  log=${XDG_STATE_HOME:-$HOME/.local/state}/deadlock-cpu-tune.log
  mkdir -p -- "${log%/*}"
  # A child process, so that set -e still stops it at the first failure.
  if ! DEADLOCK_CPU_TUNE_NOTIFY=1 timeout 120 "$BASH" "$0" "${args[@]}" > "$log" 2>&1; then
    notify-send -a Deadlock "Deadlock tuning failed" "The game starts anyway. See $log." || true
  fi
  PATH=${DEADLOCK_CPU_TUNE_GAME_PATH:-$PATH} exec "$@"
fi

file=${file:-$HOME/.local/share/Steam/steamapps/common/Deadlock/game/citadel/gameinfo.gi}
if [ ! -f "$file" ]; then
  echo "gameinfo.gi not found: $file" >&2
  exit 1
fi
file=$(realpath -- "$file")
if [[ $mode == remove ]]; then
  complock=false
elif "$complock" && [[ ! -f ${COMPLOCK_DIR:-}/particles.vpk || ! -f $COMPLOCK_DIR/sound.vpk ]]; then
  echo "--complock needs COMPLOCK_DIR with particles.vpk and sound.vpk" >&2
  exit 1
fi

notify() {
  echo "$1: $2"
  if [[ ${DEADLOCK_CPU_TUNE_NOTIFY:-} == 1 ]]; then
    notify-send -a Deadlock "$1" "$2" || true
  fi
}

# Shared CPU tuning. Keep optional scene changes out of the baseline.
convars=(
  # Particles: reduce detail, lighting and impact work during fights.
  '"r_particle_max_detail_level"                 "0"'
  '"r_limit_particle_job_duration"               "true"'
  '"r_threaded_particles"                        "1"'
  '"cl_particle_fallback_base"                   "4"'
  '"cl_particle_fallback_multiplier"             "2"'
  '"r_citadel_disable_particle_lights"           "true"'
  '"r_RainParticleDensity"                       "0"'
  '"fx_drawmetalspark"                           "false"'
  '"cl_show_splashes"                            "0"'
  '"citadel_per_weapon_per_surface_impact_effects" "false"'
  # Animation: foot IK, ground traces and facial flex for every visible hero.
  '"animgraph_footlock_enabled"                  "false"'
  '"animgraph_footlock_ik_enable"                "false"'
  '"animgraph_footlock_trace_ground_enabled"     "false"'
  '"animgraph_slowdownonslopes_enabled"          "false"'
  '"ik_final_fixup_enable"                       "0"'
  '"ik_fabrik_align_chain"                       "0"'
  '"enable_boneflex"                             "false"'
  # Bones and physics: threaded updates, fewer ragdolls and gibs.
  '"cl_bone_cache_optimization"                  "1"'
  '"phys_threaded_cloth_bone_update"             "1"'
  '"phys_threaded_kinematic_bone_update"         "1"'
  '"phys_threaded_transform_update"              "1"'
  '"ragdoll_parallel_pose_control"               "1"'
  '"g_ragdoll_important_maxcount"                "1"'
  '"func_break_max_pieces"                       "1"'
  # Entity updates from the server: decoded in parallel.
  '"cl_parallel_readpacketentities"              "1"'
  '"cl_parallel_readpacketentities_threshold"    "2"'
  '"cl_batch_entity_list_ops_during_latch"       "1"'
)

if [[ $mode != cpu && $mode != remove ]]; then
  # Leave global culling, model LOD, decals and ability effects alone.
  convars+=(
    '"sc_clutter_enable"                          "false"'
    '"r_grass_quality"                            "0"'
    '"r_world_wind_strength"                      "0"'
    '"cl_retire_low_priority_lights"              "1"'
  )
fi

if [[ $mode == competitive || $mode == performance* ]]; then
  convars+=(
    '"r_strip_invisible_during_sceneobject_update" "1"'
    '"r_late_particle_job_sync"                   "1"'
    '"sc_instanced_mesh_size_cull_bias_shadow"     "10"'
  )
fi

if [[ $mode == performance* ]]; then
  # The shadow update setting is a mask: 3 gives four slots, not three.
  convars+=(
    '"r_particle_batch_in_fullsort"              "1"'
    '"sc_allow_dithered_lod"                     "false"'
    '"r_citadel_drop_shadow_update_frequency"     "3"'
  )
fi

if [[ $mode == performance-plus ]]; then
  # Minimum particle simulation step in seconds, not a render FPS cap.
  convars+=('"r_particle_min_timestep"                  "0.020"')
fi

block=$'\t\t// >>> deadlock-cpu-tune\r\n'
for cv in "${convars[@]}"; do
  block+=$'\t\t'"$cv"$'\r\n'
done
block+=$'\t\t// <<< deadlock-cpu-tune\r\n'

# gameinfo.gi uses CRLF; lines are compared without the CR and printed as read.
# Mount after language and low-violence paths but before the base game.
rewrite() {
  BLOCK=${2:-} MOUNT=${3:-} awk '
    { line = $0; sub(/\r$/, "", line) }
    line ~ /\/\/ >>> deadlock-cpu-tune/ { skip = 1; next }
    skip { if (line ~ /\/\/ <<< deadlock-cpu-tune/) skip = 0; next }
    line == "\t\tSearchPaths" { paths = 1 }
    paths && line ~ /^\t\t\tGame[ \t]+"?citadel"?[ \t]*$/ {
      printf "%s", ENVIRON["MOUNT"]
      mounted = 1; paths = 0
    }
    line == "\t\t}" { paths = 0 }
    line == "\tConVars" { inconv = 1 }
    inconv && line == "\t}" {
      if (ENVIRON["BLOCK"] != "") printf "%s", ENVIRON["BLOCK"]
      inconv = 0; found = 1
    }
    { print }
    END { if (!found || skip || (ENVIRON["MOUNT"] != "" && !mounted)) exit 3 }
  ' "$1"
}

game=$(dirname -- "$file")
tmp=$(mktemp -d "$file.XXXXXX")
trap 'rm -rf -- "$tmp"' EXIT

if ! rewrite "$file" > "$tmp/stock"; then
  echo "No ConVars block in $file; the file layout changed, nothing written." >&2
  exit 1
fi

# Paks in priority order: where two have the same file, the first one wins.
paks=()
if [[ $mode == competitive || $mode == performance* ]]; then
  # Decorative subset of laund's Clutter Be Gone city_ambient (GameBanana
  # 722853). Its full pack also changes soul, vent, ability and trooper cues.
  vpkeditcli "$game/pak01_dir.vpk" --no-progress \
    --extract particles/empty.vpcf_c --output "$tmp/empty.vpcf_c" > /dev/null
  test -s "$tmp/empty.vpcf_c"
  for effect in \
    environment/{backdrop_street_01,candle_flame,crows_circling_tower,industrial_smoke_stack_thin} \
    environment/street_steam_0{1,2} \
    environmental/{campus_fireflies_01,factory_pollution_glow_01,street_light_glow_01,street_light_glow_02} \
    fire/simple_candle
  do
    install -Dm644 "$tmp/empty.vpcf_c" "$tmp/decor/particles/$effect.vpcf_c"
  done
  vpkeditcli "$tmp/decor" --no-progress --single-file --output "$tmp/decor.vpk" > /dev/null
  test -s "$tmp/decor.vpk"
  paks+=("$tmp/decor.vpk")
fi
if "$complock"; then
  # CompLock's copies of files the game has changed since would undo the change.
  for role in particles sound; do
    deadlock-pak-filter "$game/pak01_dir.vpk" "$COMPLOCK_DIR/$role.vpk" "$tmp/$role" >> "$tmp/report"
    if [[ -d $tmp/$role ]]; then
      vpkeditcli "$tmp/$role" --no-progress --single-file --output "$tmp/$role.vpk" > /dev/null
      test -s "$tmp/$role.vpk"
      paks+=("$tmp/$role.vpk")
    fi
  done
fi

mount=
if ((${#paks[@]})); then
  # Don't enable unrelated mods in citadel/addons.
  mount=$'\t\t\t// >>> deadlock-cpu-tune\r\n'
  mount+=$'\t\t\tGame\t\t\t\t"citadel/deadlock-cpu-tune"\r\n'
  # Otherwise the first Game path also owns cfg/user_keys_default.vcfg and writes.
  mount+=$'\t\t\tMod\t\t\t\t\tcitadel\r\n'
  mount+=$'\t\t\tWrite\t\t\t\tcitadel\r\n'
  mount+=$'\t\t\t// <<< deadlock-cpu-tune\r\n'
fi
if [ "$mode" = remove ]; then
  block=
fi
if ! rewrite "$tmp/stock" "$block" "$mount" > "$tmp/new"; then
  echo "No base citadel Game entry in SearchPaths, nothing written." >&2
  exit 1
fi

# The pak directory is ours while every file its .sha256 lists is unchanged.
addon="$game/deadlock-cpu-tune"
manifest="$addon/.sha256"
owned=false
managed=()
if [[ -d $addon && ! -L $addon && -f $manifest ]]; then
  if [[ $(<"$manifest") == *"  -" ]]; then
    # Written when there was only one pak: the hash of pak01 alone.
    if [[ -f $addon/pak01_dir.vpk && $(sha256sum < "$addon/pak01_dir.vpk") == "$(<"$manifest")" ]]; then
      owned=true
      managed=(pak01_dir.vpk)
    fi
  elif (cd -- "$addon" && sha256sum --quiet --strict --check .sha256) > /dev/null 2>&1; then
    owned=true
    while read -r _ name; do managed+=("${name#\*}"); done < "$manifest"
  fi
fi

installed=()
if ((${#paks[@]})); then
  if [[ -e $addon || -L $addon ]] && ! "$owned"; then
    echo "Refusing to overwrite an unmanaged or modified pack in $addon" >&2
    exit 1
  fi
  mkdir -p -- "$addon"
  for i in "${!paks[@]}"; do
    name=$(printf 'pak%02d_dir.vpk' $((i + 1)))
    if ! cmp -s -- "${paks[i]}" "$addon/$name"; then
      cp -- "${paks[i]}" "$addon/.$name"
      mv -T -- "$addon/.$name" "$addon/$name"
    fi
    installed+=("$name")
  done
  (cd -- "$addon" && sha256sum -- "${installed[@]}") > "$tmp/manifest"
  mv -T -- "$tmp/manifest" "$manifest"
fi

if ! cmp -s -- "$tmp/stock" "$file.stock"; then
  cp -- "$tmp/stock" "$file.stock"
fi
if ! cmp -s -- "$tmp/new" "$file"; then
  # Replace it whole, so that a run stopped halfway leaves the old file.
  cp -- "$tmp/new" "$tmp/gameinfo.gi"
  chmod --reference="$file" -- "$tmp/gameinfo.gi"
  mv -T -- "$tmp/gameinfo.gi" "$file"
fi
if "$owned"; then
  for name in "${managed[@]}"; do
    if [[ " ${installed[*]} " != *" $name "* ]]; then
      rm -f -- "$addon/$name"
    fi
  done
  if ((${#installed[@]} == 0)); then
    rm -f -- "$manifest"
    rmdir --ignore-fail-on-non-empty -- "$addon"
  fi
fi

if [ "$mode" = remove ]; then
  echo "Removed Deadlock tuning from $file"
  exit 0
fi

echo "Applied $mode profile (${#convars[@]} convars, ${#installed[@]} paks) to $file (stock copy: $file.stock)"
if "$complock"; then
  cat -- "$tmp/report"
  # Report once per list, e.g. after a game update, which files stay stock.
  seen=${XDG_STATE_HOME:-$HOME/.local/state}/deadlock-cpu-tune.complock
  if ! cmp -s -- "$tmp/report" "$seen"; then
    mkdir -p -- "${seen%/*}"
    cp -- "$tmp/report" "$seen"
    changed=0
    while IFS= read -r line; do
      if [[ $line == '  changed: '* ]]; then changed=$((changed + 1)); fi
    done < "$tmp/report"
    if ((changed)); then
      notify "CompLock: $changed files stay stock" "The game changed them after CompLock built its paks. Update pkgs/complock-paks once CompLock has new ones."
    fi
  fi
fi
if pgrep -f deadlock.exe > /dev/null; then
  echo "Deadlock is running: restart it to load them."
fi
