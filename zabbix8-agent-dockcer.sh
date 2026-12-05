cat > install-zabbix-agent2.sh <<'SCRIPT'
#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# ZABBIX AGENT 2 - UNIVERSAL DEPLOYMENT SCRIPT
# ============================================================

ZABBIX_SERVER="192.168.12.194"
ZABBIX_PORT="10051"

AGENT_IMAGE="docker-hosted.hamainsurance.net/zabbix/zabbix-agent2:alpine-8.0-latest"

INSTALL_DIR="/home/devops/containerd/zabbix-agent2"
CONTAINER_NAME="zabbix-agent2"

AGENT_HOSTNAME="$(hostname -s)"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

info() {
    echo -e "${GREEN}[INFO]${NC} $*"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $*"
}

error() {
    echo -e "${RED}[ERROR]${NC} $*"
    exit 1
}

section() {
    echo
    echo "============================================================"
    echo " $*"
    echo "============================================================"
}

trap 'echo "[ERROR] Failed at line ${LINENO}"' ERR

# ============================================================
# 01. ROOT CHECK
# ============================================================

[[ "$EUID" -eq 0 ]] || error "Run as root."

# ============================================================
# 02. GET TARGET IP ADDRESS
# ============================================================

section "TARGET HOST CONFIGURATION"

echo "Hostname: ${AGENT_HOSTNAME}"
echo
echo "Available IPv4 addresses:"
ip -br -4 addr
echo

if [[ "$#" -gt 1 ]]; then
    error "Usage: $0 [TARGET_IP]"
fi

if [[ "$#" -eq 1 ]]; then

    EXPECTED_IP="$1"

else

    read -r -p "Enter target host IP address: " EXPECTED_IP

fi

[[ -n "${EXPECTED_IP}" ]] \
    || error "IP address cannot be empty."

info "Selected IP: ${EXPECTED_IP}"

# ============================================================
# 03. IP ADDRESS VALIDATION
# ============================================================

section "HOST IP VALIDATION"

if ! ip -o -4 addr show \
    | awk '{print $4}' \
    | cut -d/ -f1 \
    | grep -Fx "${EXPECTED_IP}" >/dev/null; then

    error "IP ${EXPECTED_IP} does not belong to this host."

fi

info "Target host IP confirmed."

# ============================================================
# 04. PREFLIGHT CHECKS
# ============================================================

section "PREFLIGHT CHECKS"

command -v docker >/dev/null 2>&1 \
    || error "Docker not found."

command -v docker-compose >/dev/null 2>&1 \
    || error "docker-compose not found."

docker info >/dev/null 2>&1 \
    || error "Docker daemon unavailable."

docker-compose version \
    || error "Docker Compose unavailable."

[[ -S /var/run/docker.sock ]] \
    || error "Docker socket not found."

DOCKER_GID="$(stat -c '%g' /var/run/docker.sock)"

AGENT_IP="$(ip route get "${ZABBIX_SERVER}" \
    | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}' \
    | head -n1 || true)"

info "Hostname       : ${AGENT_HOSTNAME}"
info "Source IP      : ${AGENT_IP:-Unknown}"
info "Expected IP    : ${EXPECTED_IP}"
info "Docker GID     : ${DOCKER_GID}"
info "Zabbix Server  : ${ZABBIX_SERVER}:${ZABBIX_PORT}"
info "Docker Image   : ${AGENT_IMAGE}"
info "Install Path   : ${INSTALL_DIR}"

if [[ "${AGENT_IP}" != "${EXPECTED_IP}" ]]; then

    warn "Zabbix traffic uses source IP ${AGENT_IP:-Unknown}"
    warn "Verify firewall rules for the actual source IP."

fi

# ============================================================
# 05. EXISTING AGENT CHECK
# ============================================================

section "EXISTING AGENT CHECK"

if systemctl is-active --quiet zabbix-agent 2>/dev/null ||
   systemctl is-active --quiet zabbix-agent2 2>/dev/null; then

    error "Native Zabbix Agent is already running."

fi

if docker container inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then

    EXISTING_DIR="$(docker inspect \
        --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' \
        "${CONTAINER_NAME}")"

    [[ "${EXISTING_DIR}" == "${INSTALL_DIR}" ]] \
        || error "Existing Agent belongs to another deployment."

    warn "Existing Zabbix Agent detected."

else

    info "No existing Zabbix Agent found."

fi

# ============================================================
# 06. NETWORK CONNECTIVITY
# ============================================================

section "NETWORK CONNECTIVITY"

check_network() {

    timeout 5 bash -c \
        "true > /dev/tcp/${ZABBIX_SERVER}/${ZABBIX_PORT}" \
        2>/dev/null

}

if check_network; then

    info "Zabbix Server connectivity: OK"

else

    error "Zabbix Server connectivity failed. Check firewall."

fi

# ============================================================
# 07. PREPARE DIRECTORY AND BACKUP
# ============================================================

section "PREPARING INSTALLATION DIRECTORY"

mkdir -p "${INSTALL_DIR}"

chmod 750 "${INSTALL_DIR}"

cd "${INSTALL_DIR}"

BACKUP_DATE="$(date +%Y%m%d-%H%M%S)"

for FILE in .env docker-compose.yml; do

    if [[ -f "${FILE}" ]]; then

        cp -a "${FILE}" "${FILE}.backup-${BACKUP_DATE}"

        info "Backup created: ${FILE}.backup-${BACKUP_DATE}"

    fi

done

# ============================================================
# 08. GENERATE ENVIRONMENT FILE
# ============================================================

section "GENERATING ENVIRONMENT FILE"

cat > .env <<EOF
ZABBIX_SERVER=${ZABBIX_SERVER}
ZABBIX_PORT=${ZABBIX_PORT}
AGENT_HOSTNAME=${AGENT_HOSTNAME}
AGENT_IP=${EXPECTED_IP}
DOCKER_GID=${DOCKER_GID}
AGENT_IMAGE=${AGENT_IMAGE}
EOF

chmod 640 .env

cat .env

# ============================================================
# 09. GENERATE DOCKER COMPOSE
# ============================================================

section "GENERATING DOCKER COMPOSE"

cat > docker-compose.yml <<'EOF'
services:

  zabbix-agent2:

    image: ${AGENT_IMAGE}

    container_name: zabbix-agent2

    hostname: ${AGENT_HOSTNAME}

    restart: unless-stopped

    init: true

    network_mode: host

    pid: host

    privileged: false

    user: "1997"

    group_add:
      - "${DOCKER_GID}"

    environment:

      ZBX_HOSTNAME: "${AGENT_HOSTNAME}"

      ZBX_SERVER_HOST: "${ZABBIX_SERVER}"

      ZBX_SERVER_PORT: "${ZABBIX_PORT}"

      ZBX_ACTIVE_ALLOW: "true"

      ZBX_PASSIVE_ALLOW: "false"

      ZBX_TIMEOUT: "10"

      ZBX_DEBUGLEVEL: "3"

    volumes:

      - /:/hostfs:ro,rslave

      - /var/run/docker.sock:/var/run/docker.sock:ro

    security_opt:

      - no-new-privileges:true

    cap_drop:

      - ALL

    mem_limit: 256m

    mem_reservation: 64m

    cpus: 0.50

    stop_grace_period: 30s

    healthcheck:

      test:

        - CMD-SHELL

        - "zabbix_agent2 -t docker.ping | grep -F '[s|1]'"

      interval: 60s

      timeout: 15s

      retries: 3

      start_period: 30s

    logging:

      driver: json-file

      options:

        max-size: "10m"

        max-file: "3"

    labels:

      monitoring.component: "zabbix-agent2"

      monitoring.mode: "active"

      monitoring.hostname: "${AGENT_HOSTNAME}"

      monitoring.ip: "${AGENT_IP}"

      monitoring.server: "${ZABBIX_SERVER}"

EOF

chmod 640 docker-compose.yml

info "Docker Compose file generated."

# ============================================================
# 10. VALIDATE CONFIGURATION
# ============================================================

section "VALIDATING DOCKER COMPOSE"

docker-compose config --quiet

info "Docker Compose configuration is valid."

# ============================================================
# 11. PULL IMAGE
# ============================================================

section "PULLING IMAGE FROM INTERNAL NEXUS"

docker-compose pull zabbix-agent2

info "Docker Image pulled successfully."

# ============================================================
# 12. START AGENT
# ============================================================

section "STARTING ZABBIX AGENT 2"

docker-compose up -d --no-deps zabbix-agent2

# ============================================================
# 13. READINESS CHECK
# ============================================================

section "AGENT READINESS CHECK"

READY=false

for ATTEMPT in $(seq 1 12); do

    info "Readiness check ${ATTEMPT}/12"

    if docker exec "${CONTAINER_NAME}" \
        zabbix_agent2 -t docker.ping 2>/dev/null \
        | grep -F '[s|1]' >/dev/null; then

        READY=true

        info "Docker Plugin is ready."

        break

    fi

    sleep 5

done

if [[ "${READY}" != "true" ]]; then

    docker-compose ps

    docker-compose logs --tail 100 zabbix-agent2 || true

    error "Agent readiness check failed."

fi

# ============================================================
# 14. CONTAINER STATUS
# ============================================================

section "CONTAINER STATUS"

docker-compose ps

# ============================================================
# 15. AGENT VERSION
# ============================================================

section "AGENT VERSION"

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -V

# ============================================================
# 16. AGENT PING
# ============================================================

section "AGENT PING"

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t agent.ping

# ============================================================
# 17. DOCKER PING
# ============================================================

section "DOCKER PING"

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t docker.ping

# ============================================================
# 18. DOCKER DISCOVERY
# ============================================================

section "DOCKER DISCOVERY"

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t 'docker.containers.discovery[false]'

# ============================================================
# 19. CONTAINER COUNT
# ============================================================

section "CONTAINER COUNT"

RUNNING_CONTAINERS="$(docker ps -q | wc -l)"

TOTAL_CONTAINERS="$(docker ps -aq | wc -l)"

echo "Running Containers : ${RUNNING_CONTAINERS}"
echo "Total Containers   : ${TOTAL_CONTAINERS}"

# ============================================================
# 20. HOST RESOURCES
# ============================================================

section "HOST RESOURCES"

free -h

echo "Host CPU Count: $(nproc --all)"

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t 'vm.memory.size[total]'

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t 'vm.memory.size[available]'

docker exec "${CONTAINER_NAME}" \
    zabbix_agent2 -t system.cpu.num || true

# ============================================================
# 21. AGENT RESOURCE USAGE
# ============================================================

section "AGENT RESOURCE USAGE"

docker stats --no-stream "${CONTAINER_NAME}"

# ============================================================
# 22. HEALTH STATUS
# ============================================================

section "AGENT HEALTH STATUS"

docker inspect "${CONTAINER_NAME}" \
    --format 'Status={{.State.Status}} Health={{.State.Health.Status}} RestartCount={{.RestartCount}}'

# ============================================================
# 23. NTP AND SYSTEM TIME
# ============================================================

section "SYSTEM TIME AND NTP"

date

timedatectl status || true

# ============================================================
# 24. AGENT LOGS
# ============================================================

section "AGENT LOGS"

docker-compose logs --tail 30 zabbix-agent2

# ============================================================
# 25. FINAL NETWORK TEST
# ============================================================

section "FINAL NETWORK TEST"

NETWORK_STATUS="FAILED"

if check_network; then

    NETWORK_STATUS="OK"

    info "Zabbix Server connectivity: OK"

else

    warn "Zabbix Server connectivity: FAILED"

fi

# ============================================================
# 26. INSTALLATION SUMMARY
# ============================================================

section "INSTALLATION SUMMARY"

echo "Hostname           : ${AGENT_HOSTNAME}"
echo "Target IP          : ${EXPECTED_IP}"
echo "Source IP          : ${AGENT_IP:-Unknown}"
echo "Docker GID         : ${DOCKER_GID}"
echo "Zabbix Server      : ${ZABBIX_SERVER}"
echo "Zabbix Port        : ${ZABBIX_PORT}"
echo "Agent Mode         : Active"
echo "Docker Plugin      : PASSED"
echo "Running Containers : ${RUNNING_CONTAINERS}"
echo "Total Containers   : ${TOTAL_CONTAINERS}"
echo "Network Status     : ${NETWORK_STATUS}"
echo "Installation Path  : ${INSTALL_DIR}"
echo "CPU Limit          : 0.50 Core"
echo "RAM Limit          : 256 MiB"

# ============================================================
# 27. ZABBIX WEB UI CONFIGURATION
# ============================================================

section "ZABBIX WEB UI CONFIGURATION"

echo "Host name       : ${AGENT_HOSTNAME}"
echo "Visible name    : ${AGENT_HOSTNAME} - ${EXPECTED_IP}"
echo "Monitored by    : Server"
echo "Interfaces      : None"
echo "Agent mode      : Active"
echo "Encryption      : No encryption"
echo "Enabled         : Yes"

echo
echo "Templates:"
echo "  1. Linux by Zabbix agent active"
echo "  2. Docker by Zabbix agent 2 active"

echo
echo "Post-registration verification:"
echo
echo "cd ${INSTALL_DIR}"
echo "docker-compose ps"
echo "docker-compose logs --tail 30 zabbix-agent2"

echo
echo "============================================================"

info "Local installation completed."
info "Register the host in Zabbix Web UI."

SCRIPT

chmod 750 install-zabbix-agent2.sh

bash -n install-zabbix-agent2.sh
