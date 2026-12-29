#!/usr/bin/env bash
# Verifier-owned M11-S2 remote cleanup/proof driver. Runs on the remote Docker
# host via owbuild.py ssh (not inside a container). Inspects ALL containers
# (running + stopped/idle) mount sources, their names as secondary detail, and
# /proc/*/cmdline for active processes referencing the verifier workspace or
# workspace name; removes matching orphan containers only when their mount
# source references this exact workspace; removes remote workspace only when no
# active reference remains; deletes /tmp/lj3_m11s2_*; performs immediate recheck.
# Prints REMOTE_CLEANUP_PROOF=PASS only when blocker-free. Never prints creds.
set -u

WS_NAME="${M11S2_WORKSPACE_NAME:-luajit3_x64_m11s2_verify}"
WS="${M11S2_REMOTE_WORKSPACE:-/data/openwrt-build/workspaces/$WS_NAME}"
case "$WS" in
  /data/openwrt-build/workspaces/"$WS_NAME"|/data/openwrt-build/workspaces/"$WS_NAME"/*) ;;
  *) echo "FAIL m11s2_remote_cleanup refusing unsafe workspace path: $WS" >&2; exit 2 ;;
esac
if [ "$WS_NAME" = "." ] || [ "$WS_NAME" = ".." ] || [ -z "$WS_NAME" ]; then
  echo "FAIL m11s2_remote_cleanup invalid workspace name" >&2; exit 2
fi

blockers=0
blocker() {
  blockers=$((blockers + 1))
  echo "REMOTE_CLEANUP_BLOCKER=$*"
}

workspace_present=0
[ -e "$WS" ] && workspace_present=1
echo "REMOTE_CLEANUP_WORKSPACE=$WS"
echo "REMOTE_CLEANUP_WORKSPACE_PRESENT=$workspace_present"

docker_available=0
containers_total=0
containers_running=0
containers_stopped=0
mount_matches=0
name_matches=0
mount_detail=""
removed_containers=()

scan_docker() {
  local phase="$1"
  docker_available=0
  containers_total=0
  containers_running=0
  containers_stopped=0
  mount_matches=0
  name_matches=0
  mount_detail=""
  if ! command -v docker >/dev/null 2>&1; then
    echo "REMOTE_CLEANUP_DOCKER_AVAILABLE=0"
    blocker "docker-mount-source-unverifiable-$phase"
    return
  fi
  local cids
  if ! cids="$(docker ps -aq 2>/dev/null)"; then
    echo "REMOTE_CLEANUP_DOCKER_AVAILABLE=0"
    blocker "docker-mount-source-unverifiable-$phase"
    return
  fi
  docker_available=1
  local cid
  while IFS= read -r cid; do
    [ -n "$cid" ] || continue
    containers_total=$((containers_total + 1))
    local name status src matched
    name="$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null | sed 's#^/##' || echo unknown)"
    status="$(docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || echo unknown)"
    case "$status" in
      running|restarting) containers_running=$((containers_running + 1)) ;;
      *) containers_stopped=$((containers_stopped + 1)) ;;
    esac
    matched=0
    if [ "$name" = "$WS_NAME" ] || [ "$name" = "luajit3_x64_m11s2_verify" ]; then
      name_matches=$((name_matches + 1))
      matched=1
      mount_detail="$mount_detail name=$cid:$name:$status"
    fi
    local srcs
    srcs="$(docker inspect -f '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$cid" 2>/dev/null || true)"
    while IFS= read -r src; do
      [ -n "$src" ] || continue
      case "$src" in
        "$WS"|"$WS"/*)
          mount_matches=$((mount_matches + 1))
          matched=1
          mount_detail="$mount_detail mount=$cid:$name:$status:$src"
          ;;
      esac
    done <<EOF_SRCS
$srcs
EOF_SRCS
    if [ "$matched" -eq 1 ]; then
      # Remember matching IDs for controlled orphan-container cleanup.
      matched_ids="${matched_ids:-} $cid"
    fi
  done <<EOF_CIDS
$cids
EOF_CIDS
  echo "REMOTE_CLEANUP_DOCKER_AVAILABLE=$docker_available"
  echo "REMOTE_CLEANUP_${phase}_CONTAINERS_TOTAL=$containers_total"
  echo "REMOTE_CLEANUP_${phase}_CONTAINERS_RUNNING=$containers_running"
  echo "REMOTE_CLEANUP_${phase}_CONTAINERS_STOPPED=$containers_stopped"
  echo "REMOTE_CLEANUP_${phase}_MOUNT_MATCHES=$mount_matches"
  echo "REMOTE_CLEANUP_${phase}_NAME_MATCHES=$name_matches"
  if [ -n "$mount_detail" ]; then
    echo "REMOTE_CLEANUP_${phase}_DETAIL=$mount_detail"
  fi
}

matched_ids=""
scan_docker FIRST
if [ "$docker_available" -eq 1 ] && [ -n "$matched_ids" ]; then
  for cid in $matched_ids; do
    srcs_rm="$(docker inspect -f '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$cid" 2>/dev/null || true)"
    ok_rm=0
    while IFS= read -r src; do
      [ -n "$src" ] || continue
      case "$src" in
        "$WS"|"$WS"/*) ok_rm=1 ;;
      esac
    done <<EOF_RMS
$srcs_rm
EOF_RMS
    cname="$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null | sed 's#^/##' || echo unknown)"
    if [ "$ok_rm" -eq 1 ] || [ "$cname" = "$WS_NAME" ] || [ "$cname" = "luajit3_x64_m11s2_verify" ]; then
      if docker rm -f "$cid" >/dev/null 2>&1; then
        removed_containers+=("$cid:$cname")
        echo "REMOTE_CLEANUP_ORPHAN_CONTAINER_REMOVED=$cid:$cname"
      else
        blocker "orphan-container-removal-failed cid=$cid name=$cname"
      fi
    fi
  done
fi
if [ "${#removed_containers[@]}" -gt 0 ]; then
  echo "REMOTE_CLEANUP_ORPHAN_CONTAINERS_REMOVED=${#removed_containers[@]}"
fi

scan_proc() {
  local phase="$1"
  proc_matches=0
  proc_detail=""
  local self_pid=$$
  local f pid cmd
  # Exclude self and the complete ancestor chain (owbuild ssh -> sh -c ->
  # timeout -> bash cleanup script) so command lines carrying this workspace
  # path cannot self-match. Never excludes unrelated processes.
  declare -A ancestor=()
  local ap="$self_pid" ap_pp ap_guard=0
  while [ -n "$ap" ] && [ "$ap" -gt 1 ] && [ "$ap_guard" -lt 64 ]; do
    ancestor["$ap"]=1
    ap_guard=$((ap_guard + 1))
    ap_pp="$(awk '/^PPid:/{print $2; exit}' "/proc/$ap/status" 2>/dev/null || true)"
    if [ -z "$ap_pp" ] || [ "$ap_pp" = "0" ] || [ "$ap_pp" = "$ap" ]; then break; fi
    ap="$ap_pp"
  done
  for f in /proc/[0-9]*/cmdline; do
    [ -r "$f" ] || continue
    pid="${f#/proc/}"
    pid="${pid%/cmdline}"
    if [ -n "${ancestor[$pid]+x}" ]; then
      continue
    fi
    cmd="$(tr '\0' ' ' < "$f" 2>/dev/null || true)"
    [ -n "$cmd" ] || continue
    case "$cmd" in
      *"$WS"*|*"$WS_NAME"*)
        proc_matches=$((proc_matches + 1))
        proc_detail="$proc_detail pid=$pid cmd=$(printf '%s' "$cmd" | cut -c1-200)"
        ;;
    esac
  done
  echo "REMOTE_CLEANUP_${phase}_PROC_MATCH_COUNT=$proc_matches"
  if [ "$proc_matches" -gt 0 ]; then
    echo "REMOTE_CLEANUP_${phase}_PROC_MATCH_DETAIL=$proc_detail"
    blocker "active-process-cmdline-matches-workspace-$phase count=$proc_matches"
  fi
}
scan_proc FIRST

tmp_before=$(ls -1d /tmp/lj3_m11s2_* 2>/dev/null | wc -l | tr -d ' ')
if [ "$tmp_before" -gt 0 ]; then
  rm -rf /tmp/lj3_m11s2_* 2>/dev/null || true
fi
tmp_after=$(ls -1d /tmp/lj3_m11s2_* 2>/dev/null | wc -l | tr -d ' ')
echo "REMOTE_CLEANUP_TMP_BEFORE=$tmp_before"
echo "REMOTE_CLEANUP_TMP_AFTER=$tmp_after"
if [ "$tmp_after" -ne 0 ]; then
  blocker "remote-tmp-leftovers count=$tmp_after"
fi

# Recheck containers after controlled orphan removal and before workspace removal.
matched_ids=""
scan_docker SECOND_PRE
if [ "$docker_available" -eq 1 ] && [ -n "$matched_ids" ]; then
  blocker "containers-still-matching-after-removal ids=$matched_ids"
fi

removed=0
if [ "$workspace_present" -eq 1 ]; then
  if [ "${M11S2_CLEANUP_KEEP_WORKSPACE:-0}" = "1" ]; then
    blocker "workspace-kept-by-request present=$WS"
  elif [ "${mount_matches:-1}" -eq 0 ] && [ "${proc_matches:-1}" -eq 0 ] && [ "$docker_available" -eq 1 ]; then
    if rm -rf -- "$WS"; then
      if [ ! -e "$WS" ]; then
        removed=1
      else
        blocker "workspace-removal-incomplete path=$WS"
      fi
    else
      blocker "workspace-removal-failed path=$WS"
    fi
  else
    blocker "workspace-retained-due-active-reference present=$WS"
  fi
fi
echo "REMOTE_CLEANUP_REMOVED=$removed"
echo "REMOTE_CLEANUP_WORKSPACE_AFTER_PRESENT=$([ -e "$WS" ] && echo 1 || echo 0)"
if [ -e "$WS" ]; then
  blocker "workspace-still-present-after-cleanup path=$WS"
fi

# Immediate recheck scan (first scan and recheck both recorded).
matched_ids=""
scan_docker RECHECK
if [ "$docker_available" -eq 1 ] && [ -n "$matched_ids" ]; then
  blocker "recheck-containers-match ids=$matched_ids"
fi
scan_proc RECHECK
tmp_recheck=$(ls -1d /tmp/lj3_m11s2_* 2>/dev/null | wc -l | tr -d ' ')
echo "REMOTE_CLEANUP_RECHECK_TMP_LEFTOVERS=$tmp_recheck"
[ "$tmp_recheck" -eq 0 ] || blocker "recheck-remote-tmp-leftovers count=$tmp_recheck"
[ -e "$WS" ] && blocker "recheck-workspace-present path=$WS"

if [ "$blockers" -eq 0 ]; then
  echo "REMOTE_CLEANUP_PROOF=PASS"
  exit 0
fi
echo "REMOTE_CLEANUP_BLOCKERS=$blockers"
echo "REMOTE_CLEANUP_PROOF=FAIL"
exit 1
