#!/usr/bin/env bash
# Verifier-owned CP5 #2 (M10) remote cleanup/proof driver. Runs on the remote
# Docker host via `owbuild.py ssh` (not inside the container). It inspects all
# running container mount sources and /proc/*/cmdline for the verifier
# workspace, removes the remote workspace only when no active container or
# process references it, and proves REMOTE_CLEANUP_PROOF=PASS or prints an
# exact blocker. It never touches credentials or other workspaces.
set -u

WS_NAME="${CP5_WORKSPACE_NAME:-luajit3_x64_cp5_verify}"
WS="${CP5_REMOTE_WORKSPACE:-/data/openwrt-build/workspaces/$WS_NAME}"
case "$WS" in
  /data/openwrt-build/workspaces/"$WS_NAME"|/data/openwrt-build/workspaces/"$WS_NAME"/*) ;;
  *) echo "FAIL cp5_remote_cleanup refusing unsafe workspace path: $WS" >&2; exit 2 ;;
esac
if [ "$WS_NAME" = "." ] || [ "$WS_NAME" = ".." ] || [ -z "$WS_NAME" ]; then
  echo "FAIL cp5_remote_cleanup invalid workspace name" >&2; exit 2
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

# 1) Running container mount-source check.
docker_available=0
running=0
bad_mount=0
bad_mount_detail=""
if command -v docker >/dev/null 2>&1 && docker ps -q >/tmp/lj3_cp5_cleanup_docker_ps.$$ 2>/tmp/lj3_cp5_cleanup_docker_ps.err.$$; then
  docker_available=1
  running=$(wc -l < /tmp/lj3_cp5_cleanup_docker_ps.$$ | tr -d ' ')
  while IFS= read -r cid; do
    [ -n "$cid" ] || continue
    cname=$(docker inspect -f '{{.Name}}' "$cid" 2>/dev/null || echo "unknown")
    srcs=$(docker inspect -f '{{range .Mounts}}{{.Source}}{{"\n"}}{{end}}' "$cid" 2>/dev/null || true)
    while IFS= read -r src; do
      [ -n "$src" ] || continue
      case "$src" in
        "$WS"|"$WS"/*)
          bad_mount=$((bad_mount + 1))
          bad_mount_detail="$bad_mount_detail $cid:$cname:$src"
          ;;
      esac
    done <<EOF_SRCS
$srcs
EOF_SRCS
  done < /tmp/lj3_cp5_cleanup_docker_ps.$$
else
  if [ -e /tmp/lj3_cp5_cleanup_docker_ps.err.$$ ]; then
    head -3 /tmp/lj3_cp5_cleanup_docker_ps.err.$$ >&2 || true
  fi
  blocker "docker-mount-source-unverifiable"
fi
rm -f /tmp/lj3_cp5_cleanup_docker_ps.$$ /tmp/lj3_cp5_cleanup_docker_ps.err.$$
echo "REMOTE_CLEANUP_DOCKER_AVAILABLE=$docker_available"
echo "REMOTE_CLEANUP_RUNNING_CONTAINERS=$running"
echo "REMOTE_CLEANUP_BAD_MOUNT_COUNT=$bad_mount"
if [ "$bad_mount" -gt 0 ]; then
  echo "REMOTE_CLEANUP_BAD_MOUNT_DETAIL=$bad_mount_detail"
  blocker "active-container-mount-source-matches-workspace count=$bad_mount"
fi

# 2) /proc/*/cmdline active process check. Skip self and parent; script is
# fed over stdin (base64 decoded) so its own command line does not embed WS.
proc_matches=0
proc_detail=""
self_pid=$$
parent_pid=$PPID
for f in /proc/[0-9]*/cmdline; do
  [ -r "$f" ] || continue
  pid="${f#/proc/}"
  pid="${pid%/cmdline}"
  if [ "$pid" = "$self_pid" ] || [ "$pid" = "$parent_pid" ]; then
    continue
  fi
  cmd=$(tr '\0' ' ' < "$f" 2>/dev/null || true)
  [ -n "$cmd" ] || continue
  case "$cmd" in
    *"$WS"*|*"$WS_NAME"*)
      # Ignore this cleanup shell's own ancestors if any inherit the script
      # via stdin; they do not carry the literal path, so a match is real.
      proc_matches=$((proc_matches + 1))
      proc_detail="$proc_detail pid=$pid cmd=$(printf '%s' "$cmd" | cut -c1-180)"
      ;;
  esac
done
echo "REMOTE_CLEANUP_PROC_MATCH_COUNT=$proc_matches"
if [ "$proc_matches" -gt 0 ]; then
  echo "REMOTE_CLEANUP_PROC_MATCH_DETAIL=$proc_detail"
  blocker "active-process-cmdline-matches-workspace count=$proc_matches"
fi

# 3) Remote host /tmp verifier temp files.
tmp_before=$(ls -1d /tmp/lj3_cp5_* 2>/dev/null | wc -l | tr -d ' ')
if [ "$tmp_before" -gt 0 ]; then
  rm -rf /tmp/lj3_cp5_* 2>/dev/null || true
fi
tmp_after=$(ls -1d /tmp/lj3_cp5_* 2>/dev/null | wc -l | tr -d ' ')
echo "REMOTE_CLEANUP_TMP_BEFORE=$tmp_before"
echo "REMOTE_CLEANUP_TMP_AFTER=$tmp_after"
if [ "$tmp_after" -ne 0 ]; then
  blocker "remote-tmp-leftovers count=$tmp_after"
fi

# 4) Remove the workspace only if no active container or process matches.
removed=0
if [ "$workspace_present" -eq 1 ]; then
  if [ "${CP5_CLEANUP_KEEP_WORKSPACE:-0}" = "1" ]; then
    blocker "workspace-kept-by-request present=$WS"
  elif [ "$bad_mount" -eq 0 ] && [ "$proc_matches" -eq 0 ] && [ "$docker_available" -eq 1 ]; then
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

# 5) Proof must be complete and blocker-free.
if [ -e "$WS" ]; then
  blocker "workspace-still-present-after-cleanup path=$WS"
fi
if [ "$blockers" -eq 0 ]; then
  echo "REMOTE_CLEANUP_PROOF=PASS"
  exit 0
fi
echo "REMOTE_CLEANUP_BLOCKERS=$blockers"
echo "REMOTE_CLEANUP_PROOF=FAIL"
exit 1
