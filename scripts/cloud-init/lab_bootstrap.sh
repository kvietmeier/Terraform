#!/bin/bash
###=============================================================================###
# lab_bootstrap.sh — single source of truth for multi-cloud lab VM bootstrap
#
# Invoked by cloud-init (see cloud-init-universal.yaml). Safe to run standalone
# as root for debugging:  sudo bash lab_bootstrap.sh
#
# Covers: AWS, Azure, GCP (and OCI NTP if present) on Debian/Ubuntu and
# RHEL/Rocky/CentOS/Azure Linux.
#
# Env knobs:
#   INSTALL_BENCH_TOOLS=true|false   Compile fio/iperf/dool/sockperf/elbencho
#                                    (default: true for benchmark lab images)
#   CLONE_LAB_SCRIPTS=true|false     Ignored / retired — kvietmeier/scripts is gone.
#                                    Kept only so old user-data env vars do not break.
#   CLONE_TOOLS_REPOS=true|false     Clone sys-perf-tools + system-tools into
#                                    /home/strata/tools (default: true)
#
# Author: Karl Vietmeier
# License: Apache 2.0
###=============================================================================###

set -u
# Do NOT use set -e globally — bench compiles must not fail the whole bootstrap.

INSTALL_BENCH_TOOLS="${INSTALL_BENCH_TOOLS:-true}"
CLONE_LAB_SCRIPTS="${CLONE_LAB_SCRIPTS:-false}"
CLONE_TOOLS_REPOS="${CLONE_TOOLS_REPOS:-true}"
# Shared SSH / Ansible user created by cloud-init + this script
LAB_USER="${LAB_USER:-strata}"

LOG_FILE="/tmp/cloud-init-out.txt"
BOOT_LOG="/tmp/lab_bootstrap-out.log"

exec > >(tee -a "$BOOT_LOG") 2>&1
echo "lab_bootstrap.sh started at $(date)"
echo "INSTALL_BENCH_TOOLS=${INSTALL_BENCH_TOOLS} CLONE_LAB_SCRIPTS=${CLONE_LAB_SCRIPTS} CLONE_TOOLS_REPOS=${CLONE_TOOLS_REPOS}"

log() { echo "$*" | tee -a "$LOG_FILE"; }

log_and_continue() {
    local desc="$1"
    shift
    log ">> $desc"
    if "$@"; then
        log "OK: $desc"
        return 0
    fi
    log "WARN: $desc failed (continuing)"
    return 0
}

wait_for_locks() {
    echo "Waiting for package/user locks..."
    local i=0
    if command -v fuser >/dev/null 2>&1; then
        while fuser /var/lib/dpkg/lock-frontend /var/lib/apt/lists/lock \
              /var/cache/dnf/metadata_lock.pid >/dev/null 2>&1; do
            sleep 5
            i=$((i + 1))
            [[ $i -gt 60 ]] && break
        done
    fi
    while [[ -f /etc/passwd.lock || -f /etc/group.lock || -f /etc/ptmp || -f /etc/gtmp ]]; do
        sleep 2
        i=$((i + 1))
        [[ $i -gt 60 ]] && break
    done
}

is_debian() { [[ -f /etc/debian_version ]]; }
is_rhel() {
    [[ -f /etc/redhat-release || -f /etc/azurelinux-release || -f /etc/mariner-release ]]
}

###-----------------------------------------------------------------------------###
### Disable auto-updates / host firewalls (bench stability)
###-----------------------------------------------------------------------------###
disable_noise() {
    if is_debian; then
        cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "0";
APT::Periodic::Unattended-Upgrade "0";
EOF
        systemctl stop unattended-upgrades apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
        systemctl disable unattended-upgrades apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
        systemctl mask unattended-upgrades apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
        command -v ufw >/dev/null 2>&1 && ufw disable || true
    elif is_rhel; then
        systemctl stop dnf-automatic.timer firewalld nftables 2>/dev/null || true
        systemctl disable dnf-automatic.timer firewalld nftables 2>/dev/null || true
    fi
}

###-----------------------------------------------------------------------------###
### Passwordless sudo for lab accounts (wheel / sudo / google-sudoers)
### GCP metadata users (e.g. karlv) land in google-sudoers; strata uses wheel/sudo.
###-----------------------------------------------------------------------------###
ensure_passwordless_sudo() {
    cat > /etc/sudoers.d/90-lab-nopasswd <<'EOF'
# Managed by lab_bootstrap.sh — lab VMs only
%wheel ALL=(ALL) NOPASSWD:ALL
%sudo ALL=(ALL) NOPASSWD:ALL
%google-sudoers ALL=(ALL) NOPASSWD:ALL
EOF
    chmod 440 /etc/sudoers.d/90-lab-nopasswd

    # Explicit drop-in if cloud-init already created strata without sudoers.d
    if id -u "$LAB_USER" >/dev/null 2>&1; then
        echo "$LAB_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$LAB_USER"
        chmod 440 "/etc/sudoers.d/$LAB_USER"
    fi

    if visudo -cf /etc/sudoers >/dev/null 2>&1; then
        log "OK: passwordless sudo for wheel/sudo/google-sudoers"
    else
        log "WARN: sudoers validation failed — check /etc/sudoers.d/90-lab-nopasswd"
    fi
}

###-----------------------------------------------------------------------------###
### Copy the cloud key pair onto strata (Ansible uses strata, not ubuntu)
### AWS/Azure/GCP inject the key into the image default / metadata user only.
###-----------------------------------------------------------------------------###
prepare_ansible_ssh() {
    local home="$1"
    local src=""
    local candidate line

    for candidate in \
        /home/ubuntu/.ssh/authorized_keys \
        /home/rocky/.ssh/authorized_keys \
        /home/cloud-user/.ssh/authorized_keys \
        /home/ec2-user/.ssh/authorized_keys \
        /home/azureuser/.ssh/authorized_keys \
        /home/opc/.ssh/authorized_keys \
        /home/karlv/.ssh/authorized_keys \
        /root/.ssh/authorized_keys
    do
        if [[ -s "$candidate" ]]; then
            src="$candidate"
            break
        fi
    done

    # Fallback: first non-empty authorized_keys under /home (GCP metadata users)
    if [[ -z "$src" ]]; then
        for candidate in /home/*/.ssh/authorized_keys; do
            [[ -s "$candidate" ]] || continue
            [[ "$candidate" == /home/$LAB_USER/* ]] && continue
            src="$candidate"
            break
        done
    fi

    if [[ -z "$src" ]]; then
        log "WARN: no cloud SSH key found; $LAB_USER is not yet reachable by Ansible"
        return 0
    fi

    mkdir -p "$home/.ssh"
    touch "$home/.ssh/authorized_keys"
    while IFS= read -r line; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        grep -qxF "$line" "$home/.ssh/authorized_keys" || echo "$line" >> "$home/.ssh/authorized_keys"
    done < "$src"
    chmod 700 "$home/.ssh"
    chmod 600 "$home/.ssh/authorized_keys"
    chown -R "$LAB_USER:$LAB_USER" "$home/.ssh"
    log "OK: copied SSH key from $src to $LAB_USER"
}

###-----------------------------------------------------------------------------###
### strata + shell defaults
###-----------------------------------------------------------------------------###
ensure_lab_user() {
    wait_for_locks
    if ! id -u "$LAB_USER" >/dev/null 2>&1; then
        local grp="wheel"
        is_debian && grp="sudo"
        useradd -m -s /bin/bash -G "$grp" "$LAB_USER"
        echo "$LAB_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$LAB_USER"
        chmod 440 "/etc/sudoers.d/$LAB_USER"
    fi

    local home="/home/$LAB_USER"
    mkdir -p "$home/output" "$home/git" "$home/tools" /root/git

    # Append once (idempotent marker)
    local marker="# >>> lab_bootstrap aliases >>>"
    local aliases
    aliases=$(cat <<'EOF'
# >>> lab_bootstrap aliases >>>
alias la="ls -Av"
alias ls="ls -hF --color=auto"
alias l="ls -CFv"
alias ll='ls -lhvF --group-directories-first'
alias lla='ls -alhvF --group-directories-first'
alias grep='grep --color=auto'
alias cdb='cd -'
alias cdu='cd ..'
alias df='df -kh'
alias du='du -h'
set -o vi
bind 'set bell-style none' 2>/dev/null || true
# <<< lab_bootstrap aliases <<<
EOF
)

    for rc in "$home/.bashrc" /root/.bashrc; do
        touch "$rc"
        if ! grep -qF "$marker" "$rc" 2>/dev/null; then
            printf '\n%s\n' "$aliases" >> "$rc"
        fi
    done
    chown -R "$LAB_USER:$LAB_USER" "$home"
    prepare_ansible_ssh "$home"
}

###-----------------------------------------------------------------------------###
### Build dependencies (only when compiling bench tools)
###-----------------------------------------------------------------------------###
install_build_deps() {
    wait_for_locks
    if is_debian; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y
        apt-get install -y \
            build-essential debhelper cmake autoconf pkg-config libtool \
            libboost-dev libboost-program-options-dev libboost-system-dev libboost-thread-dev \
            libssl-dev libncurses-dev libnuma-dev libaio-dev librdmacm1 \
            libcurl4-openssl-dev uuid-dev zlib1g-dev libarchive-dev \
            git python3-dev chrony psmisc curl
    elif is_rhel; then
        dnf groupinstall -y "Development Tools" || true
        dnf install -y epel-release || true
        dnf install -y \
            cmake autoconf libtool pkgconf-pkg-config \
            numactl-devel libaio-devel boost-devel ncurses-devel \
            openssl-devel rdma-core libcurl-devel libuuid-devel \
            zlib zlib-devel libarchive-devel \
            git python3-devel chrony psmisc curl
    else
        log "WARN: unknown distro; skipping build deps"
    fi
}

###-----------------------------------------------------------------------------###
### Cloud-aware chrony (AWS / Azure / GCP / OCI)
###-----------------------------------------------------------------------------###
configure_chrony() {
    local conf
    if is_debian; then
        conf="/etc/chrony/chrony.conf"
        mkdir -p /etc/chrony
    else
        conf="/etc/chrony.conf"
    fi

    local server_line="pool pool.ntp.org iburst"

    # Order matters: probe cloud metadata endpoints
    if curl -s --connect-timeout 1 -H "Metadata-Flavor: Google" \
        http://169.254.169.254/computeMetadata/v1/ >/dev/null 2>&1; then
        server_line="server metadata.google.internal iburst"          # GCP
    elif curl -s --connect-timeout 1 -H "Metadata:true" \
        "http://169.254.169.254/metadata/instance?api-version=2021-02-01" >/dev/null 2>&1; then
        server_line="server 169.254.169.254 prefer iburst"            # Azure
    elif curl -s --connect-timeout 1 http://169.254.169.254/opc/v1/instance/ >/dev/null 2>&1; then
        server_line="server 169.254.169.254 iburst"                   # OCI
    elif curl -s --connect-timeout 1 http://169.254.169.254/latest/meta-data/ >/dev/null 2>&1; then
        server_line="server 169.254.169.123 prefer iburst"            # AWS
    fi

    cat > "$conf" <<EOF
# Managed by lab_bootstrap.sh
$server_line
driftfile /var/lib/chrony/drift
makestep 1.0 3
rtcsync
EOF

    systemctl enable --now chronyd 2>/dev/null || systemctl enable --now chrony 2>/dev/null || true
    log "chrony: $server_line"
}

###-----------------------------------------------------------------------------###
### Bench tool compiles (soft-fail per tool)
###-----------------------------------------------------------------------------###
smart_build() {
    local url="$1" dir="$2" cmd="$3"
    mkdir -p /root/git
    cd /root/git || return 0
    if [[ -d "$dir" ]]; then
        log "skip $dir (already present)"
        return 0
    fi
    log_and_continue "clone $dir" git clone "$url" "$dir"
    if [[ ! -d "$dir" ]]; then
        return 0
    fi
    (
        cd "/root/git/$dir" || exit 1
        eval "$cmd"
    ) && log "OK: build $dir" || log "WARN: build $dir failed"
}

install_bench_tools() {
    smart_build "https://github.com/scottchiefbaker/dool.git" "dool" \
        "./install.py"

    smart_build "https://github.com/axboe/fio.git" "fio" \
        "./configure && make -j\$(nproc) && make install"

    smart_build "https://github.com/esnet/iperf.git" "iperf" \
        "./configure && make -j\$(nproc) && make install && echo /usr/local/lib > /etc/ld.so.conf.d/iperf.conf && ldconfig"

    smart_build "https://github.com/mellanox/sockperf" "sockperf" \
        "./autogen.sh && ./configure && make -j\$(nproc) && make install"

    local el_cmd
    if is_rhel; then
        el_cmd="find . -name CMakeCache.txt -delete; \
            export OPENSSL_ROOT_DIR=/usr OPENSSL_LIBRARIES=/usr/lib64 OPENSSL_INCLUDE_DIR=/usr/include; \
            make S3_SUPPORT=1 -j\$(nproc) && make rpm && dnf install -y ./packaging/RPMS/x86_64/elbencho*.rpm"
    else
        el_cmd="make S3_SUPPORT=1 -j\$(nproc) && make install"
    fi
    smart_build "https://github.com/breuner/elbencho.git" "elbencho" "$el_cmd"
}

# Legacy flag only — never clones kvietmeier/scripts (retired / private).
clone_lab_scripts() {
    log "CLONE_LAB_SCRIPTS ignored — kvietmeier/scripts retired; use ~/tools/{sys-perf-tools,system-tools}"
}

# Clone personal tool repos for strata (Ubuntu + CentOS/RHEL-family alike).
# Layout: /home/strata/tools/{sys-perf-tools,system-tools}
clone_tools_repos() {
    local home="/home/$LAB_USER"
    local tools="$home/tools"
    local name url dest

    mkdir -p "$tools"
    export GIT_TERMINAL_PROMPT=0

    # name|url
    for entry in \
        "sys-perf-tools|https://github.com/kvietmeier/sys-perf-tools.git" \
        "system-tools|https://github.com/kvietmeier/system-tools.git"
    do
        name="${entry%%|*}"
        url="${entry##*|}"
        dest="$tools/$name"
        if [[ -d "$dest/.git" ]]; then
            log "tools/$name already cloned"
            continue
        fi
        log_and_continue "clone tools/$name" \
            git -c credential.helper= clone --depth 1 "$url" "$dest"
    done

    chown -R "$LAB_USER:$LAB_USER" "$tools" 2>/dev/null || true
}

###-----------------------------------------------------------------------------###
### Core utilities — distro-specific names (YAML packages: is portable-only)
###-----------------------------------------------------------------------------###
install_core_utils() {
    wait_for_locks
    if is_debian; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y || true
        log_and_continue "install dnsutils" apt-get install -y dnsutils
        log_and_continue "install bpfcc-tools" apt-get install -y bpfcc-tools
        log_and_continue "install linux-perf" apt-get install -y linux-perf
    elif is_rhel; then
        dnf install -y epel-release || true
        log_and_continue "install bind-utils" dnf install -y bind-utils
        log_and_continue "install bcc-tools" dnf install -y bcc-tools
        log_and_continue "install perf" dnf install -y perf
    else
        log "WARN: unknown distro; skipping core utils (dig/bcc/perf)"
    fi
    command -v dig >/dev/null 2>&1 && log "OK: dig present" || log "WARN: dig missing"
    command -v perf >/dev/null 2>&1 && log "OK: perf present" || log "WARN: perf missing"
}

###-----------------------------------------------------------------------------###
### Storage / S3 clients (NFS + awscli + s3cmd) — always; distro-specific names
###-----------------------------------------------------------------------------###
install_storage_clients() {
    wait_for_locks
    if is_debian; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y || true
        log_and_continue "install nfs-common" apt-get install -y nfs-common
        log_and_continue "install awscli" apt-get install -y awscli
        log_and_continue "install s3cmd" apt-get install -y s3cmd
    elif is_rhel; then
        dnf install -y epel-release || true
        log_and_continue "install nfs-utils" dnf install -y nfs-utils
        log_and_continue "install awscli" dnf install -y awscli
        if ! command -v aws >/dev/null 2>&1; then
            log ">> install awscliv2 (official zip)"
            (
                cd /tmp || exit 1
                curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip \
                    && unzip -qo awscliv2.zip \
                    && ./aws/install -i /usr/local/aws-cli -b /usr/local/bin
            ) && log "OK: install awscliv2" || log "WARN: install awscliv2 failed (continuing)"
        fi
        log_and_continue "install s3cmd" dnf install -y s3cmd
    else
        log "WARN: unknown distro; skipping NFS/aws/s3cmd clients"
    fi
    command -v mount.nfs >/dev/null 2>&1 && log "OK: mount.nfs present" || log "WARN: mount.nfs missing"
    command -v aws >/dev/null 2>&1 && log "OK: aws $(aws --version 2>&1 | head -1)" || log "WARN: aws missing"
    command -v s3cmd >/dev/null 2>&1 && log "OK: s3cmd present" || log "WARN: s3cmd missing"
}

###-----------------------------------------------------------------------------###
### Main
###-----------------------------------------------------------------------------###
main() {
    disable_noise
    ensure_passwordless_sudo
    ensure_lab_user
    configure_chrony
    install_core_utils
    install_storage_clients

    if [[ "$INSTALL_BENCH_TOOLS" == "true" ]]; then
        install_build_deps
        install_bench_tools
    else
        log "Skipping bench tool compile (INSTALL_BENCH_TOOLS=false)"
    fi

    if [[ "$CLONE_LAB_SCRIPTS" == "true" ]]; then
        clone_lab_scripts
    fi

    if [[ "$CLONE_TOOLS_REPOS" == "true" ]]; then
        clone_tools_repos
    fi

    log "lab_bootstrap.sh completed at $(date)"
    echo "lab_bootstrap.sh completed at $(date)" > /root/CONFIGURED_BY_LAB_BOOTSTRAP
}

main "$@"
