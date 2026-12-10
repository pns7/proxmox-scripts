#!/usr/bin/env bash
# Zabbix 8.0 LTS (MySQL/MariaDB + Apache + Agent 2) em LXC Debian 13 no Proxmox
# Uso: bash -c "$(curl -fsSL https://raw.githubusercontent.com/pns7/proxmox-scripts/main/ct/zabbix8.sh)"

set -Eeuo pipefail

REPO_RAW="https://raw.githubusercontent.com/pns7/proxmox-scripts/main"
INSTALL_URL="${REPO_RAW}/install/zabbix8-install.sh"

# Variáveis ajustáveis (podem ser passadas antes do comando)
HOSTNAME_CT="${HOSTNAME_CT:-zabbix}"
CORES="${CORES:-2}"
RAM="${RAM:-4096}"
SWAP="${SWAP:-512}"
DISK="${DISK:-8}"
BRIDGE="${BRIDGE:-vmbr0}"
CTID="${CTID:-$(pvesh get /cluster/nextid)}"

msg() { echo -e "\e[1;32m[+]\e[0m $*"; }
err() { echo -e "\e[1;31m[x]\e[0m $*" >&2; exit 1; }
trap 'err "Falha na linha $LINENO. Container ${CTID} pode ter ficado parcial (remova com: pct destroy ${CTID} --purge)."' ERR

[[ $EUID -eq 0 ]] || err "Execute como root no host Proxmox."
command -v pct >/dev/null || err "Este script deve ser executado em um host Proxmox VE."

# Storage de templates
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-$(pvesm status -content vztmpl | awk 'NR>1{print $1}' | head -n1)}"
[[ -n "$TEMPLATE_STORAGE" ]] || err "Nenhum storage com suporte a templates (vztmpl) encontrado."

# Storage do disco do container
if [[ -z "${STORAGE:-}" ]]; then
  if pvesm status -content rootdir | awk 'NR>1{print $1}' | grep -qx "local-lvm"; then
    STORAGE="local-lvm"
  else
    STORAGE="$(pvesm status -content rootdir | awk 'NR>1{print $1}' | head -n1)"
  fi
fi
[[ -n "$STORAGE" ]] || err "Nenhum storage com suporte a containers (rootdir) encontrado."

msg "CTID: ${CTID} | Storage: ${STORAGE} | Templates: ${TEMPLATE_STORAGE} | Bridge: ${BRIDGE}"

# Template Debian 13
msg "Atualizando lista de templates..."
pveam update >/dev/null
TEMPLATE="$(pveam available --section system | awk '{print $2}' | grep '^debian-13-standard' | sort -V | tail -n1)"
[[ -n "$TEMPLATE" ]] || err "Template Debian 13 não encontrado. Atualize o Proxmox (pve-container/pveam)."

if ! pveam list "$TEMPLATE_STORAGE" | grep -q "$TEMPLATE"; then
  msg "Baixando template ${TEMPLATE}..."
  pveam download "$TEMPLATE_STORAGE" "$TEMPLATE"
fi

# Criação do container
msg "Criando container LXC ${CTID}..."
pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE}" \
  --hostname "$HOSTNAME_CT" \
  --cores "$CORES" \
  --memory "$RAM" \
  --swap "$SWAP" \
  --rootfs "${STORAGE}:${DISK}" \
  --net0 "name=eth0,bridge=${BRIDGE},ip=dhcp" \
  --features nesting=1 \
  --unprivileged 1 \
  --onboot 1 \
  --tags monitoring \
  --ostype debian

msg "Iniciando container..."
pct start "$CTID"

# Aguarda rede
msg "Aguardando rede do container..."
for i in {1..60}; do
  if pct exec "$CTID" -- bash -c "getent hosts repo.zabbix.com >/dev/null 2>&1"; then
    break
  fi
  sleep 2
  [[ $i -eq 60 ]] && err "Container sem acesso à internet/DNS. Verifique bridge e DHCP."
done

# Baixa e executa o instalador dentro do container
msg "Baixando instalador..."
TMP_INSTALL="$(mktemp)"
curl -fsSL "$INSTALL_URL" -o "$TMP_INSTALL"
pct push "$CTID" "$TMP_INSTALL" /root/zabbix8-install.sh --perms 0755
rm -f "$TMP_INSTALL"

msg "Instalando Zabbix 8.0 LTS (pode levar alguns minutos)..."
pct exec "$CTID" -- bash /root/zabbix8-install.sh

IP="$(pct exec "$CTID" -- hostname -I | awk '{print $1}')"

echo
msg "Instalação concluída!"
echo "  Container ID : ${CTID}"
echo "  Acesse       : http://${IP}/zabbix"
echo "  Login padrão : Admin / zabbix  (troque a senha)"
echo "  Credenciais do banco em: pct exec ${CTID} -- cat /root/zabbix.creds"
