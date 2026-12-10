#!/usr/bin/env bash
# Zabbix 8.0 LTS (MariaDB/MySQL + Apache + Agent 2) em LXC Debian 13 no Proxmox
# Uso: bash -c "$(curl -fsSL https://raw.githubusercontent.com/pns7/proxmox-scripts/main/ct/zabbix8.sh)"

set -Eeuo pipefail

REPO_RAW="https://raw.githubusercontent.com/pns7/proxmox-scripts/main"
INSTALL_URL="${REPO_RAW}/install/zabbix8-install.sh"
APP="Zabbix 8.0 LTS"
BACKTITLE="Proxmox Scripts - ${APP}"

# ---------- Valores padrão ----------
CTID=""
HOSTNAME_CT="zabbix"
CORES="2"
RAM="4096"
SWAP="512"
DISK="20"
BRIDGE="vmbr0"
IP_MODE="dhcp"
IP_CIDR=""
GATEWAY=""
VLAN=""
MTU=""
DNS=""
SEARCHDOMAIN=""
ROOT_PASS=""
UNPRIVILEGED="1"
STORAGE=""
TEMPLATE_STORAGE=""

# ---------- Funções auxiliares ----------
msg() { echo -e "\e[1;32m[+]\e[0m $*"; }
warn() { echo -e "\e[1;33m[!]\e[0m $*"; }
err() { trap - ERR; echo -e "\e[1;31m[x]\e[0m $*" >&2; exit 1; }
cancel() { trap - ERR; echo "Cancelado pelo usuário."; exit 0; }
trap 'err "Falha na linha $LINENO. Se o container ${CTID:-?} foi criado parcialmente, remova com: pct destroy ${CTID:-ID} --purge"' ERR

ask() { # ask VAR "Pergunta" "padrão"
  local __v
  __v=$(whiptail --backtitle "$BACKTITLE" --title "$APP" --inputbox "$2" 10 64 "$3" 3>&1 1>&2 2>&3) || cancel
  printf -v "$1" '%s' "$__v"
}

ask_password() {
  local p1 p2
  while true; do
    p1=$(whiptail --backtitle "$BACKTITLE" --title "$APP" --passwordbox "Senha do root do container (vazio = sem senha, acesso apenas via 'pct enter'):" 10 64 "" 3>&1 1>&2 2>&3) || cancel
    if [[ -z "$p1" ]]; then
      ROOT_PASS=""
      return
    fi
    if [[ ${#p1} -lt 5 ]]; then
      whiptail --backtitle "$BACKTITLE" --msgbox "A senha deve ter pelo menos 5 caracteres." 8 56
      continue
    fi
    p2=$(whiptail --backtitle "$BACKTITLE" --title "$APP" --passwordbox "Confirme a senha do root:" 10 64 "" 3>&1 1>&2 2>&3) || cancel
    if [[ "$p1" == "$p2" ]]; then
      ROOT_PASS="$p1"
      return
    fi
    whiptail --backtitle "$BACKTITLE" --msgbox "As senhas não conferem. Tente novamente." 8 50
  done
}

id_in_use() {
  pvesh get /cluster/resources --type vm --output-format json 2>/dev/null | grep -Eq "\"vmid\"[[:space:]]*:[[:space:]]*${1}([^0-9]|$)" && return 0
  [[ -f "/etc/pve/lxc/${1}.conf" || -f "/etc/pve/qemu-server/${1}.conf" ]] && return 0
  return 1
}

choose_ctid() {
  local suggested input
  suggested="$(pvesh get /cluster/nextid)"
  while true; do
    ask input "ID do container (CT ID).\nSugestão de ID livre: ${suggested}" "${CTID:-$suggested}"
    if [[ ! "$input" =~ ^[0-9]+$ ]] || (( input < 100 )); then
      whiptail --backtitle "$BACKTITLE" --msgbox "ID inválido. Use um número inteiro maior ou igual a 100." 8 60
      continue
    fi
    if id_in_use "$input"; then
      whiptail --backtitle "$BACKTITLE" --msgbox "O ID ${input} já está em uso. Escolha outro." 8 60
      continue
    fi
    CTID="$input"
    break
  done
}

choose_storage() {
  local items=() name type
  while read -r name type _; do
    items+=("$name" "$type")
  done < <(pvesm status -content rootdir | awk 'NR>1{print $1, $2}')
  [[ ${#items[@]} -gt 0 ]] || err "Nenhum storage com suporte a containers (rootdir) encontrado."
  STORAGE=$(whiptail --backtitle "$BACKTITLE" --title "$APP" --menu "Storage do disco do container:" 18 64 8 "${items[@]}" 3>&1 1>&2 2>&3) || cancel
}

default_storage() {
  if pvesm status -content rootdir | awk 'NR>1{print $1}' | grep -qx "local-lvm"; then
    STORAGE="local-lvm"
  else
    STORAGE="$(pvesm status -content rootdir | awk 'NR>1{print $1}' | head -n1)"
  fi
  [[ -n "$STORAGE" ]] || err "Nenhum storage com suporte a containers (rootdir) encontrado."
}

advanced_settings() {
  choose_ctid
  ask HOSTNAME_CT "Hostname:" "$HOSTNAME_CT"
  ask CORES "Número de vCPUs:" "$CORES"
  ask RAM "Memória RAM (MB):" "$RAM"
  ask SWAP "Swap (MB):" "$SWAP"
  ask DISK "Tamanho do disco (GB):" "$DISK"
  choose_storage
  ask BRIDGE "Bridge de rede:" "$BRIDGE"

  if whiptail --backtitle "$BACKTITLE" --title "$APP" --yesno "Usar IP estático?\n\nSim = IP fixo\nNão = DHCP" 11 50 --defaultno; then
    IP_MODE="static"
    while true; do
      ask IP_CIDR "IP com máscara (ex: 192.168.10.50/24):" "$IP_CIDR"
      [[ "$IP_CIDR" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] && break
      whiptail --backtitle "$BACKTITLE" --msgbox "Formato inválido. Use IP/CIDR, por exemplo 192.168.10.50/24." 8 62
    done
    while true; do
      ask GATEWAY "Gateway (ex: 192.168.10.1):" "$GATEWAY"
      [[ "$GATEWAY" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && break
      whiptail --backtitle "$BACKTITLE" --msgbox "Gateway inválido." 8 40
    done
  fi

  ask VLAN "VLAN Tag (deixe vazio para nenhuma):" "$VLAN"
  ask MTU "MTU (deixe vazio para padrão):" "$MTU"
  ask DNS "Servidor DNS (vazio = usar do host):" "$DNS"
  ask SEARCHDOMAIN "Search domain (vazio = usar do host):" "$SEARCHDOMAIN"
  ask_password

  if whiptail --backtitle "$BACKTITLE" --title "$APP" --yesno "Tipo de container:\n\nSim = Unprivileged (recomendado)\nNão = Privileged" 11 55; then
    UNPRIVILEGED="1"
  else
    UNPRIVILEGED="0"
  fi
}

# ---------- Verificações ----------
[[ $EUID -eq 0 ]] || err "Execute como root no host Proxmox."
command -v pct >/dev/null || err "Este script deve ser executado em um host Proxmox VE."
command -v whiptail >/dev/null || err "whiptail não encontrado."

ARCH="$(dpkg --print-architecture)"   # amd64 ou arm64

# ---------- Menu inicial ----------
MODE=$(whiptail --backtitle "$BACKTITLE" --title "$APP" --menu "Escolha o modo de instalação:" 14 64 2 \
  "default" "Configurações padrão (pergunta só o ID)" \
  "advanced" "Configurações avançadas (IP, VLAN, recursos...)" 3>&1 1>&2 2>&3) || cancel

if [[ "$MODE" == "advanced" ]]; then
  advanced_settings
else
  choose_ctid
  default_storage
fi

TEMPLATE_STORAGE="$(pvesm status -content vztmpl | awk 'NR>1{print $1}' | head -n1)"
[[ -n "$TEMPLATE_STORAGE" ]] || err "Nenhum storage com suporte a templates (vztmpl) encontrado."

# ---------- Rede ----------
NET0="name=eth0,bridge=${BRIDGE}"
if [[ "$IP_MODE" == "static" ]]; then
  NET0+=",ip=${IP_CIDR},gw=${GATEWAY}"
else
  NET0+=",ip=dhcp"
fi
[[ -n "$VLAN" ]] && NET0+=",tag=${VLAN}"
[[ -n "$MTU" ]] && NET0+=",mtu=${MTU}"

# ---------- Resumo ----------
SUMMARY="ID: ${CTID}
Hostname: ${HOSTNAME_CT}
vCPU: ${CORES} | RAM: ${RAM} MB | Swap: ${SWAP} MB | Disco: ${DISK} GB
Storage: ${STORAGE}
Rede: ${NET0}
DNS: ${DNS:-padrão do host} | Domain: ${SEARCHDOMAIN:-padrão do host}
Privilegiado: $([[ "$UNPRIVILEGED" == "1" ]] && echo não || echo sim)
Senha root: $([[ -n "$ROOT_PASS" ]] && echo definida || echo não definida)
Arquitetura: ${ARCH}"

whiptail --backtitle "$BACKTITLE" --title "Confirmar criação" --yesno "${SUMMARY}\n\nCriar o container com estas configurações?" 21 70 || cancel

# ---------- Template Debian 13 (arquitetura do host) ----------
# 1) Procura template local já baixado, com a mesma arquitetura do host
TEMPLATE="$(pveam list "$TEMPLATE_STORAGE" | awk '{print $1}' | sed 's|.*/||' \
  | grep -E "^debian-13-standard_.*_${ARCH}\.tar\.(zst|gz|xz)$" | sort -V | tail -n1 || true)"

if [[ -n "$TEMPLATE" ]]; then
  msg "Usando template local existente: ${TEMPLATE}"
else
  msg "Template Debian 13 (${ARCH}) não encontrado localmente. Baixando..."
  pveam update >/dev/null
  TEMPLATE="$(pveam available --section system | awk '{print $2}' \
    | grep -E "^debian-13-standard_.*_${ARCH}\.tar\.(zst|gz|xz)$" | sort -V | tail -n1 || true)"
  [[ -n "$TEMPLATE" ]] || err "Template Debian 13 (${ARCH}) não encontrado. Atualize o Proxmox."
  pveam download "$TEMPLATE_STORAGE" "$TEMPLATE"
fi

# ---------- Criação do container ----------
msg "Criando container LXC ${CTID}..."
PCT_ARGS=(
  --hostname "$HOSTNAME_CT"
  --cores "$CORES"
  --memory "$RAM"
  --swap "$SWAP"
  --rootfs "${STORAGE}:${DISK}"
  --net0 "$NET0"
  --features nesting=1
  --unprivileged "$UNPRIVILEGED"
  --onboot 1
  --tags monitoring
  --ostype debian
)
[[ -n "$DNS" ]] && PCT_ARGS+=(--nameserver "$DNS")
[[ -n "$SEARCHDOMAIN" ]] && PCT_ARGS+=(--searchdomain "$SEARCHDOMAIN")
[[ -n "$ROOT_PASS" ]] && PCT_ARGS+=(--password "$ROOT_PASS")

pct create "$CTID" "${TEMPLATE_STORAGE}:vztmpl/${TEMPLATE}" "${PCT_ARGS[@]}"

msg "Iniciando container..."
pct start "$CTID"

# ---------- Aguarda rede ----------
msg "Aguardando rede do container..."
for i in {1..60}; do
  if pct exec "$CTID" -- bash -c "getent hosts repo.zabbix.com >/dev/null 2>&1"; then
    break
  fi
  sleep 2
  [[ $i -eq 60 ]] && err "Container sem acesso à internet/DNS. Verifique IP, gateway, VLAN e DNS."
done

# ---------- Instalador ----------
msg "Baixando instalador..."
TMP_INSTALL="$(mktemp)"
curl -fsSL "$INSTALL_URL" -o "$TMP_INSTALL"
pct push "$CTID" "$TMP_INSTALL" /root/zabbix8-install.sh --perms 0755
rm -f "$TMP_INSTALL"

msg "Instalando ${APP} (pode levar alguns minutos)..."
pct exec "$CTID" -- bash /root/zabbix8-install.sh

# ---------- SSH (somente se senha definida) ----------
if [[ -n "$ROOT_PASS" ]]; then
  msg "Habilitando acesso SSH root por senha..."
  pct exec "$CTID" -- bash -c "apt-get install -y openssh-server >/dev/null 2>&1; \
    sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config; \
    systemctl enable --now ssh >/dev/null 2>&1; systemctl restart ssh" || warn "Não foi possível configurar o SSH."
fi

IP="$(pct exec "$CTID" -- hostname -I | awk '{print $1}')"

echo
msg "Instalação concluída!"
echo "  Container ID : ${CTID}"
echo "  Acesse       : http://${IP}/zabbix"
echo "  Login padrão : Admin / zabbix  (troque a senha)"
echo "  Credenciais do banco: pct exec ${CTID} -- cat /root/zabbix.creds"
