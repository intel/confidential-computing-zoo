#!/usr/bin/env bash

# Copyright (c) 2026 Intel Corporation
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Legacy launcher for N isolated containers built from the prebuilt image
# layout. The selectable runtime-image workflow is intentionally separate and
# must be bootstrapped with its own site-specific Kubernetes configuration.
# Instances share the host KVM and vhost-vsock devices. Each kubelet gets its
# own cgroup root (/cczoo/<name>) so concurrent instances do not share kubepods.
# Private cgroup namespaces on this host are domain-threaded and kubelet cannot
# enter them, so the default is --cgroupns host.
#
#   ./start_coco_instances.sh up --count 2
#   ./start_coco_instances.sh up --count 4 --jobs 2
#   ./start_coco_instances.sh up --names coco-a,coco-b
#   ./start_coco_instances.sh status
#   ./start_coco_instances.sh exec -- kubectl get nodes
#   ./start_coco_instances.sh down
#   ./start_coco_instances.sh down --rm
#
# TIMING output from this script is host Docker plus kubeadm node bootstrap.
# It does not create a confidential Pod and does not measure TDVF or td-shim.
# Pod and firmware timings are in ../benchmarks/.

set -euo pipefail

IMAGE="${COCO_IMAGE:-asterinas/coco:0.18.0-20260603}"
PREFIX="${COCO_PREFIX:-coco-tdx}"
COUNT="${COCO_COUNT:-2}"
NETWORK="${COCO_NETWORK:-bridge}"
TMPFS_SIZE="${COCO_TMPFS_SIZE:-8g}"
CGROUPNS="${COCO_CGROUPNS:-host}"
JOBS="${COCO_JOBS:-0}"
STATE_DIR="${COCO_STATE_DIR:-/var/tmp/cczoo-coco-instances}"
SEED_FROM="${COCO_SEED_FROM:-}"
REGISTRY_ADDRESS="${COCO_REGISTRY_ADDRESS:-}"
K8S_SERVICE_CIDR="${K8S_SERVICE_CIDR:-10.96.0.0/12}"
FORCE=0
DRY_RUN=0
REMOVE=0
SKIP_BOOTSTRAP=0
NAMES_CSV=""
COMMAND=""
EXEC_ARGS=()

fail() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "INFO: $*"; }
epoch_ns() { date +%s%N; }
seconds_between() {
  awk -v start="$1" -v end="$2" 'BEGIN { printf "%.3f\n", (end - start) / 1000000000 }'
}

usage() {
  cat <<'EOF'
Usage: start_coco_instances.sh <command> [options]

Compatibility note: this launcher supports the legacy prebuilt image layout.
For the selectable runtime image, follow runtime-image/README.md instead.

Commands:
  up        Create or start instances, then bootstrap Kubernetes
  status    Show managed instances
  exec      Run a command in every instance (use -- before the command)
  down      Stop instances recorded by the last up

Options:
  --count N             Number of instances when --names is omitted (default: 2)
  --prefix NAME         Instance name prefix (default: coco-tdx)
                        Instance i is named <prefix>-<i>, starting at 1.
  --names LIST          Comma-separated names. Overrides --count.
  --image IMAGE         CoCo image (default: asterinas/coco:0.18.0-20260603)
  --network NAME        Docker network (default: bridge)
  --tmpfs-size SIZE     Size of each containerd tmpfs (default: 8g)
  --cgroupns MODE       host or private (default: host)
  --jobs N              Max concurrent start/bootstrap tasks (default: count)
  --seed-from NAME      Copy the Linux TDX runtime from an existing container
  --registry ADDRESS    Guest-visible registry mirror, for example 172.18.0.1:5000
  --state-dir DIR       Instance record directory
  --skip-bootstrap      Only start the containers
  --force               Remove an existing container with the same name first
  --rm                  With down, remove containers instead of only stopping them
  --dry-run             Print actions without changing Docker
  -h, --help            Show this help

Extend to more instances by raising --count or passing --names. Each instance
gets its own pod CIDR (10.244.0.0/16, 10.245.0.0/16, ...) and cgroup root
(/cczoo/<name>). --cgroupns private cannot run kubelet on a domain-threaded
Docker cgroup.

After up:
  export COCO_CONTAINER=coco-tdx-1
  docker exec -e KUBECONFIG=/etc/kubernetes/super-admin.conf \
    "$COCO_CONTAINER" kubectl get nodes
EOF
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "missing command: $1"
}

ensure_host_limits() {
  local current desired=1024
  current="$(cat /proc/sys/fs/inotify/max_user_instances)"
  (( current >= desired )) && return 0
  info "raising fs.inotify.max_user_instances from ${current} to ${desired}"
  sysctl -w "fs.inotify.max_user_instances=${desired}" >/dev/null
}

parse_args() {
  [[ $# -ge 1 ]] || { usage; exit 2; }
  case "$1" in
    up|status|exec|down|help|-h|--help) COMMAND="$1"; shift ;;
    *) fail "unknown command: $1 (try --help)" ;;
  esac
  [[ "$COMMAND" != "help" && "$COMMAND" != "-h" && "$COMMAND" != "--help" ]] || { usage; exit 0; }

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --count) COUNT="${2:?--count requires a value}"; shift 2 ;;
      --prefix) PREFIX="${2:?--prefix requires a value}"; shift 2 ;;
      --names) NAMES_CSV="${2:?--names requires a value}"; shift 2 ;;
      --image) IMAGE="${2:?--image requires a value}"; shift 2 ;;
      --network) NETWORK="${2:?--network requires a value}"; shift 2 ;;
      --tmpfs-size) TMPFS_SIZE="${2:?--tmpfs-size requires a value}"; shift 2 ;;
      --cgroupns) CGROUPNS="${2:?--cgroupns requires private or host}"; shift 2 ;;
      --jobs) JOBS="${2:?--jobs requires a value}"; shift 2 ;;
      --seed-from) SEED_FROM="${2:?--seed-from requires a container name}"; shift 2 ;;
      --registry) REGISTRY_ADDRESS="${2:?--registry requires an address}"; shift 2 ;;
      --state-dir) STATE_DIR="${2:?--state-dir requires a path}"; shift 2 ;;
      --skip-bootstrap) SKIP_BOOTSTRAP=1; shift ;;
      --force) FORCE=1; shift ;;
      --rm) REMOVE=1; shift ;;
      --dry-run) DRY_RUN=1; shift ;;
      --help|-h) usage; exit 0 ;;
      --)
        shift
        EXEC_ARGS=("$@")
        break
        ;;
      *)
        if [[ "$COMMAND" == "exec" ]]; then
          EXEC_ARGS=("$@")
          break
        fi
        fail "unknown option: $1"
        ;;
    esac
  done

  [[ "$COUNT" =~ ^[1-9][0-9]*$ ]] || fail "--count must be a positive integer"
  [[ "$JOBS" =~ ^[0-9]+$ ]] || fail "--jobs must be a non-negative integer"
  [[ "$CGROUPNS" == "private" || "$CGROUPNS" == "host" ]] || fail "--cgroupns must be private or host"
  [[ "$PREFIX" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "invalid --prefix: $PREFIX"
  [[ "$TMPFS_SIZE" =~ ^[1-9][0-9]*[kKmMgG]?$ ]] || fail "invalid --tmpfs-size: $TMPFS_SIZE"
}

names_from_args() {
  local -a names=()
  local raw name index=1
  if [[ -n "$NAMES_CSV" ]]; then
    IFS=',' read -r -a names <<<"$NAMES_CSV"
  else
    for ((index = 1; index <= COUNT; index++)); do
      names+=("${PREFIX}-${index}")
    done
  fi
  [[ ${#names[@]} -gt 0 ]] || fail "no instance names"
  for name in "${names[@]}"; do
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail "invalid instance name: $name"
  done
  printf '%s\n' "${names[@]}"
}

pod_cidr_for_index() {
  local index="$1"
  local octet=$((243 + index))
  # index 1 keeps the image default 10.244.0.0/16. Later indexes continue
  # through 10.255.0.0/16, then 11.0.0.0/16, without touching 10.96.0.0/12.
  if (( octet <= 255 )); then
    echo "10.${octet}.0.0/16"
    return 0
  fi
  local extra=$((octet - 256))
  (( extra <= 255 )) || fail "automatic pod CIDR supports at most 268 instances"
  echo "11.${extra}.0.0/16"
}

declare -A NAME_INDEX=()

assign_indexes() {
  local index=1 name
  NAME_INDEX=()
  for name in "$@"; do
    NAME_INDEX["$name"]=$index
    index=$((index + 1))
  done
}

index_of_name() {
  local name="$1"
  if [[ -n "${NAME_INDEX[$name]:-}" ]]; then
    echo "${NAME_INDEX[$name]}"
    return 0
  fi
  if [[ "$name" =~ -([0-9]+)$ ]]; then
    echo "${BASH_REMATCH[1]}"
    return 0
  fi
  fail "cannot assign a pod CIDR index to $name"
}

bridge_cidr() {
  docker network inspect "$NETWORK" --format '{{(index .IPAM.Config 0).Subnet}}'
}

no_proxy_for_instances() {
  local bridge="$1"
  shift
  local cidrs=("localhost" "127.0.0.1" "::1" "$bridge" "$K8S_SERVICE_CIDR")
  local name
  for name in "$@"; do
    cidrs+=("$(pod_cidr_for_index "$(index_of_name "$name")")")
  done
  local joined="" cidr
  for cidr in "${cidrs[@]}"; do
    [[ -n "$joined" ]] && joined+=","
    joined+="$cidr"
  done
  echo "$joined"
}

write_instances() {
  local names_file="$STATE_DIR/instances"
  : >"$names_file"
  printf '%s\n' "$@" >>"$names_file"
}

read_instances() {
  local names_file="$STATE_DIR/instances"
  [[ -f "$names_file" ]] || fail "no instances recorded in $names_file; run up first"
  mapfile -t INSTANCES <"$names_file"
  [[ ${#INSTANCES[@]} -gt 0 ]] || fail "instance list is empty: $names_file"
}

run_or_echo() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf 'DRY-RUN:'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

run_parallel() {
  local fn="$1"
  shift
  local -a items=("$@")
  local jobs="$JOBS"
  local fifo slot_fd=3
  [[ ${#items[@]} -gt 0 ]] || return 0
  (( jobs > 0 )) || jobs=${#items[@]}
  (( jobs > ${#items[@]} )) && jobs=${#items[@]}

  local fifo_dir
  fifo_dir="$(mktemp -d "$STATE_DIR/slots.XXXXXX")"
  fifo="$fifo_dir/fifo"
  mkfifo -m 600 "$fifo"
  # Use a high fd so docker/kubelet helpers can keep using 0-3.
  slot_fd=9
  eval "exec ${slot_fd}<>\"\$fifo\""
  rm -f "$fifo"

  local i
  for ((i = 0; i < jobs; i++)); do
    echo >&"$slot_fd"
  done

  local item pid
  local -a pids=()
  for item in "${items[@]}"; do
    read -r -u "$slot_fd"
    (
      status=0
      "$fn" "$item" || status=$?
      echo >&"$slot_fd"
      exit "$status"
    ) &
    pids+=("$!")
  done

  local status=0
  for pid in "${pids[@]}"; do
    wait "$pid" || status=1
  done
  eval "exec ${slot_fd}>&-"
  rm -rf "$fifo_dir"
  return "$status"
}

instance_log() {
  echo "$STATE_DIR/logs/$1.log"
}

verify_private_path() {
  local path="$1"
  [[ ! -L "$path" ]] || fail "state path must not be a symlink: $path"
  [[ -d "$path" ]] || fail "state path is not a directory: $path"
  [[ "$(stat -c %u "$path")" == "${EUID}" ]] || \
    fail "state path is not owned by the current user: $path"
  chmod 700 "$path"
}

prepare_state() {
  local parent owner mode component current=""
  local -a state_components
  [[ "$STATE_DIR" == /* ]] || fail "state directory must be an absolute path: $STATE_DIR"
  parent="$(dirname "$STATE_DIR")"
  IFS=/ read -r -a state_components <<<"$parent"
  for component in "${state_components[@]}"; do
    [[ -n "$component" ]] || continue
    current+="/$component"
    [[ ! -L "$current" ]] || fail "state path component must not be a symlink: $current"
  done
  [[ -d "$parent" ]] || fail "state parent directory is missing: $parent"
  owner="$(stat -c %u "$parent")"
  mode="$(stat -c %A "$parent")"
  [[ "$owner" == "${EUID}" || "${mode:9:1}" == "t" ]] || \
    fail "state parent must be owned by the current user or have the sticky bit: $parent"
  [[ ! -L "$STATE_DIR" ]] || fail "state directory must not be a symlink: $STATE_DIR"
  mkdir -p -m 700 "$STATE_DIR"
  verify_private_path "$STATE_DIR"
  mkdir -p -m 700 "$STATE_DIR/logs" "$STATE_DIR/results"
  verify_private_path "$STATE_DIR/logs"
  verify_private_path "$STATE_DIR/results"
}

container_state() {
  local name="$1"
  if ! docker container inspect "$name" >/dev/null 2>&1; then
    echo missing
    return 0
  fi
  docker inspect "$name" --format '{{.State.Status}}'
}

start_container() {
  local name="$1"
  local index cidr state
  index="$(index_of_name "$name")"
  cidr="$(pod_cidr_for_index "$index")"
  state="$(container_state "$name")"
  if [[ "$DRY_RUN" -eq 0 ]]; then
    echo "$cidr" >"$STATE_DIR/results/${name}.cidr"
  fi

  if [[ "$state" != "missing" && "$FORCE" -eq 1 ]]; then
    info "$name: removing existing container"
    run_or_echo docker rm -f "$name"
    state=missing
  fi

  if [[ "$state" == "running" ]]; then
    info "$name: already running"
    return 0
  fi
  if [[ "$state" == "exited" || "$state" == "created" ]]; then
    info "$name: starting existing container"
    run_or_echo docker start "$name"
    return 0
  fi
  [[ "$state" == "missing" ]] || fail "$name: unexpected container state $state"

  local -a args=(
    docker run -d
    --name "$name"
    --privileged
    --cgroupns "$CGROUPNS"
    --network "$NETWORK"
    --device /dev/kvm
    --device /dev/vhost-vsock
    --tmpfs "/var/lib/containerd/tmpmounts:rw,size=${TMPFS_SIZE}"
    --tmpfs "/var/lib/containerd-nydus:rw,size=${TMPFS_SIZE}"
    --label cczoo.coco.managed=true
    --label "cczoo.coco.prefix=${PREFIX}"
    --label "cczoo.coco.index=${index}"
    --label "cczoo.coco.pod_cidr=${cidr}"
    -e "POD_CIDR=${cidr}"
    -e "K8S_SERVICE_CIDR=${K8S_SERVICE_CIDR}"
    -e "NO_PROXY=${NO_PROXY_VALUE}"
    -e "no_proxy=${NO_PROXY_VALUE}"
  )
  local var
  for var in HTTP_PROXY HTTPS_PROXY http_proxy https_proxy; do
    if [[ -n "${!var:-}" ]]; then
      args+=(-e "${var}=${!var}")
    fi
  done
  args+=("$IMAGE" tail -f /dev/null)
  info "$name: creating container (pod CIDR $cidr, cgroupns $CGROUPNS)"
  run_or_echo "${args[@]}"
}

copy_seed_path() {
  local dest="$1"
  local path="$2"
  local tmp item parent
  docker exec "$SEED_FROM" test -e "$path" || {
    info "$dest: seed source has no $path"
    return 0
  }
  tmp="$(mktemp -d)"
  item="$(basename "$path")"
  parent="$(dirname "$path")"
  docker cp "$SEED_FROM:$path" "$tmp/$item"
  docker exec "$dest" mkdir -p "$parent"
  docker cp "$tmp/$item" "$dest:$parent/"
  rm -rf "$tmp"
}

seed_runtime() {
  local name="$1"
  [[ -n "$SEED_FROM" ]] || return 0
  [[ "$DRY_RUN" -eq 1 ]] && { info "$name: would seed runtime from $SEED_FROM"; return 0; }
  info "$name: seeding Linux TDX runtime from $SEED_FROM"
  copy_seed_path "$name" /opt/coco/prebuilt/linux-coco-tdx
  copy_seed_path "$name" /opt/coco/config/configuration-qemu-tdx-linux.toml
  copy_seed_path "$name" /opt/coco/config/configuration-qemu-tdx-linux-signed.toml
  copy_seed_path "$name" /etc/containerd/conf.d/60-linux-coco-tdx.toml
  copy_seed_path "$name" /etc/containerd/conf.d/61-kata-qemu-tdx-linux-signed.toml
  copy_seed_path "$name" /opt/coco/manifests/runtimeclass-kata-qemu-tdx-linux.yaml
}

configure_cgroup_root() {
  local name="$1"
  local root="/cczoo/${name}"
  [[ "$DRY_RUN" -eq 1 ]] && { info "$name: would set kubelet cgroupRoot=$root"; return 0; }
  info "$name: setting kubelet cgroupRoot=$root"
  docker exec "$name" bash -lc "
    set -euo pipefail
    template=/opt/coco/config/kubeadm/coco-init.yaml
    if grep -q '^cgroupRoot:' \"\$template\"; then
      sed -i 's|^cgroupRoot:.*|cgroupRoot: ${root}|' \"\$template\"
    else
      sed -i '/^cgroupDriver: cgroupfs/a cgroupRoot: ${root}' \"\$template\"
    fi
    # kubelet does not create a missing cgroupRoot, and a nested path needs
    # controllers enabled on the parent before the child exists.
    parent=/sys/fs/cgroup/cczoo
    instance=\"\${parent}/${name}\"
    mkdir -p \"\$parent\"
    echo '+cpuset +cpu +io +memory +hugetlb +pids' > \"\$parent/cgroup.subtree_control\"
    mkdir -p \"\$instance\"
    echo '+cpuset +cpu +io +memory +hugetlb +pids' > \"\$instance/cgroup.subtree_control\"
    test -s \"\$instance/cgroup.controllers\"
    grep -n 'cgroupRoot:' \"\$template\"
  "
}

bootstrap_k8s() {
  local name="$1"
  local index cidr
  [[ "$SKIP_BOOTSTRAP" -eq 0 ]] || return 0
  [[ "$DRY_RUN" -eq 1 ]] && { info "$name: would bootstrap Kubernetes"; return 0; }
  index="$(index_of_name "$name")"
  cidr="$(pod_cidr_for_index "$index")"
  configure_cgroup_root "$name"
  info "$name: bootstrapping Kubernetes"
  docker exec \
    -e KUBECONFIG=/etc/kubernetes/super-admin.conf \
    -e POD_CIDR="$cidr" \
    "$name" bash -lc '
      set -euo pipefail
      if ! /opt/coco/setup-coco-k8s.sh; then
        echo "setup failed once; retrying after containerd settles" >&2
        sleep 5
        /opt/coco/setup-coco-k8s.sh || exit 1
      fi
      export KUBECONFIG=/etc/kubernetes/super-admin.conf
      ready=0
      for _ in $(seq 1 90); do
        if kubectl get nodes >/dev/null 2>&1; then
          ready=1
          break
        fi
        sleep 2
      done
      [[ "$ready" -eq 1 ]] || { echo "Kubernetes API did not become ready" >&2; exit 1; }
      kubectl wait --for=condition=Ready node --all --timeout=180s
      kubectl get nodes -o wide
      if [[ -f /opt/coco/manifests/runtimeclass-kata-qemu-tdx-linux.yaml ]]; then
        kubectl apply -f /opt/coco/manifests/runtimeclass-kata-qemu-tdx-linux.yaml
        kubectl get runtimeclass kata-qemu-tdx-linux
      fi
    '
}

configure_registry() {
  local name="$1"
  [[ -n "$REGISTRY_ADDRESS" ]] || return 0
  local script
  script="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../nano_bot/scripts" && pwd)/configure_guest_registry_mirror.sh"
  [[ -x "$script" ]] || fail "registry helper is missing: $script"
  [[ "$DRY_RUN" -eq 1 ]] && { info "$name: would configure registry $REGISTRY_ADDRESS"; return 0; }
  info "$name: configuring guest registry mirror $REGISTRY_ADDRESS"
  CONTAINER_NAME="$name" \
    REGISTRY_ADDRESS="$REGISTRY_ADDRESS" \
    LINUX_INITRD=/opt/coco/prebuilt/asterinas-coco/kata-containers-initrd.img \
    bash "$script"
}

prepare_one() {
  local name="$1"
  local log status=0
  log="$(instance_log "$name")"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    start_container "$name"
    seed_runtime "$name"
    bootstrap_k8s "$name"
    configure_registry "$name"
    return 0
  fi
  # A group on the left of || disables set -e, which previously marked a
  # failed bootstrap as ready. Run the steps in a subshell and capture $?.
  set +e
  (
    set -euo pipefail
    total_start="$(epoch_ns)"
    phase_start="$(epoch_ns)"
    start_container "$name"
    seconds_between "$phase_start" "$(epoch_ns)" >"$STATE_DIR/results/${name}.container.seconds"
    phase_start="$(epoch_ns)"
    seed_runtime "$name"
    seconds_between "$phase_start" "$(epoch_ns)" >"$STATE_DIR/results/${name}.seed.seconds"
    phase_start="$(epoch_ns)"
    bootstrap_k8s "$name"
    seconds_between "$phase_start" "$(epoch_ns)" >"$STATE_DIR/results/${name}.bootstrap.seconds"
    phase_start="$(epoch_ns)"
    configure_registry "$name"
    seconds_between "$phase_start" "$(epoch_ns)" >"$STATE_DIR/results/${name}.registry.seconds"
    seconds_between "$total_start" "$(epoch_ns)" >"$STATE_DIR/results/${name}.total.seconds"
  ) >"$log" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    echo ok >"$STATE_DIR/results/${name}.status"
    info "$name: ready (log $log)"
  else
    echo failed >"$STATE_DIR/results/${name}.status"
    echo "ERROR: $name failed; last log lines:" >&2
    tail -n 40 "$log" >&2 || true
  fi
  return "$status"
}

# pull_s/container_s/seed_s/bootstrap_s/wall_s stop at node Ready.
# They are not CoCo Pod, QEMU/TDX, TDVF, or td-shim startup times.
print_timings() {
  local pull_seconds="$1"
  local wall_seconds="$2"
  local name container_s seed_s bootstrap_s total_s
  info "TIMING pull_s=${pull_seconds} wall_s=${wall_seconds}"
  for name in "${INSTANCES[@]}"; do
    container_s="$(cat "$STATE_DIR/results/${name}.container.seconds" 2>/dev/null || echo -)"
    seed_s="$(cat "$STATE_DIR/results/${name}.seed.seconds" 2>/dev/null || echo -)"
    bootstrap_s="$(cat "$STATE_DIR/results/${name}.bootstrap.seconds" 2>/dev/null || echo -)"
    total_s="$(cat "$STATE_DIR/results/${name}.total.seconds" 2>/dev/null || echo -)"
    info "TIMING name=${name} container_s=${container_s} seed_s=${seed_s} bootstrap_s=${bootstrap_s} total_s=${total_s}"
  done
}

cmd_up() {
  require_cmd docker
  [[ -e /dev/kvm ]] || fail "/dev/kvm is missing"
  [[ -e /dev/vhost-vsock ]] || fail "/dev/vhost-vsock is missing"
  ensure_host_limits
  if [[ "$CGROUPNS" == "private" ]]; then
    info "private cgroupns cannot run kubelet when the Docker scope is domain threaded; use host"
  fi
  if [[ -n "$SEED_FROM" && "$DRY_RUN" -eq 0 ]]; then
    docker container inspect "$SEED_FROM" >/dev/null 2>&1 || fail "seed container not found: $SEED_FROM"
  fi

  prepare_state
  mapfile -t INSTANCES < <(names_from_args)
  [[ ${#INSTANCES[@]} -gt 0 ]] || fail "no instance names"
  assign_indexes "${INSTANCES[@]}"
  if [[ "$DRY_RUN" -eq 0 ]]; then
    write_instances "${INSTANCES[@]}"
  fi
  (( JOBS > 0 )) || JOBS=${#INSTANCES[@]}

  if [[ -z "${HTTP_PROXY:-}" && -n "${http_proxy:-}" ]]; then
    export HTTP_PROXY="$http_proxy"
  fi
  if [[ -z "${HTTPS_PROXY:-}" && -n "${https_proxy:-}" ]]; then
    export HTTPS_PROXY="$https_proxy"
  fi
  if [[ -z "${http_proxy:-}" && -n "${HTTP_PROXY:-}" ]]; then
    export http_proxy="$HTTP_PROXY"
  fi
  if [[ -z "${https_proxy:-}" && -n "${HTTPS_PROXY:-}" ]]; then
    export https_proxy="$HTTPS_PROXY"
  fi

  local pull_seconds="0.000"
  if [[ "$DRY_RUN" -eq 0 ]]; then
    info "pulling $IMAGE"
    local pull_start pull_end
    pull_start="$(epoch_ns)"
    docker pull "$IMAGE"
    pull_end="$(epoch_ns)"
    pull_seconds="$(seconds_between "$pull_start" "$pull_end")"
    printf '%s\n' "$pull_seconds" >"$STATE_DIR/results/pull.seconds"
  else
    info "would pull $IMAGE"
  fi
  NO_PROXY_VALUE="$(no_proxy_for_instances "$(bridge_cidr)" "${INSTANCES[@]}")"
  info "NO_PROXY=$NO_PROXY_VALUE"
  info "starting ${#INSTANCES[@]} instance(s) with $JOBS job(s)"

  local status=0 wall_start wall_seconds
  wall_start="$(epoch_ns)"
  run_parallel prepare_one "${INSTANCES[@]}" || status=1
  wall_seconds="$(seconds_between "$wall_start" "$(epoch_ns)")"
  if [[ "$DRY_RUN" -eq 0 ]]; then
    printf '%s\n' "$wall_seconds" >"$STATE_DIR/results/wall.seconds"
    print_timings "$pull_seconds" "$wall_seconds"
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    info "dry-run complete: ${INSTANCES[*]}"
    return "$status"
  fi
  cmd_status || true
  return "$status"
}

cmd_status() {
  require_cmd docker
  prepare_state
  if [[ ! -f "$STATE_DIR/instances" ]]; then
    info "no recorded instances in $STATE_DIR"
    return 0
  fi
  read_instances
  printf '%-24s %-12s %-18s %s\n' NAME DOCKER POD_CIDR BOOTSTRAP
  local name docker_state cidr bootstrap
  for name in "${INSTANCES[@]}"; do
    docker_state="$(container_state "$name")"
    cidr="-"
    bootstrap="-"
    [[ -f "$STATE_DIR/results/${name}.cidr" ]] && cidr="$(<"$STATE_DIR/results/${name}.cidr")"
    [[ -f "$STATE_DIR/results/${name}.status" ]] && bootstrap="$(<"$STATE_DIR/results/${name}.status")"
    printf '%-24s %-12s %-18s %s\n' "$name" "$docker_state" "$cidr" "$bootstrap"
  done
}

cmd_exec() {
  require_cmd docker
  [[ ${#EXEC_ARGS[@]} -gt 0 ]] || fail "exec requires a command after --"
  read_instances
  local name status=0
  for name in "${INSTANCES[@]}"; do
    echo "===== $name ====="
    docker exec -e KUBECONFIG=/etc/kubernetes/super-admin.conf "$name" "${EXEC_ARGS[@]}" || status=1
  done
  return "$status"
}

cmd_down() {
  require_cmd docker
  read_instances
  prepare_state
  (( JOBS > 0 )) || JOBS=${#INSTANCES[@]}
  stop_one() {
    local name="$1"
    if [[ "$(container_state "$name")" == "missing" ]]; then
      info "$name: already absent"
      return 0
    fi
    if [[ "$REMOVE" -eq 1 ]]; then
      info "$name: removing"
      run_or_echo docker rm -f "$name"
    else
      info "$name: stopping"
      run_or_echo docker stop "$name"
    fi
  }
  run_parallel stop_one "${INSTANCES[@]}"
  if [[ "$REMOVE" -eq 1 && "$DRY_RUN" -eq 0 ]]; then
    rm -f "$STATE_DIR/instances"
  fi
}

main() {
  parse_args "$@"
  case "$COMMAND" in
    up) cmd_up ;;
    status) cmd_status ;;
    exec) cmd_exec ;;
    down) cmd_down ;;
  esac
}

main "$@"
