#!/usr/bin/env bash
# Instalador Zabbix 8.0 LTS: MariaDB + Apache + Agent 2 (Debian 13)

set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C.UTF-8
export LANG=C.UTF-8
APT_OPTS=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

TIMEZONE="${TIMEZONE:-America/Sao_Paulo}"

log() { echo -e "\e[1;34m[zabbix]\e[0m $*"; }

log "Atualizando sistema e instalando dependências..."
apt-get update -y
apt-get upgrade "${APT_OPTS[@]}"
apt-get install "${APT_OPTS[@]}" wget curl ca-certificates gnupg fping locales openssl mariadb-server apache2

log "Configurando locale..."
sed -i 's/^# en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^# pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
update-locale LANG=en_US.UTF-8
export LANG=en_US.UTF-8
unset LC_ALL

log "Configurando fuso horário (${TIMEZONE})..."
if [ -f "/usr/share/zoneinfo/${TIMEZONE}" ]; then
  ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
  echo "${TIMEZONE}" > /etc/timezone
else
  log "Aviso: fuso ${TIMEZONE} não encontrado, mantendo o atual."
fi

log "Adicionando repositório Zabbix 8.0 LTS..."
wget -q https://repo.zabbix.com/zabbix/8.0/release/debian/pool/main/z/zabbix-release/zabbix-release_latest_8.0+debian13_all.deb -O /tmp/zabbix-release.deb
dpkg -i /tmp/zabbix-release.deb
rm -f /tmp/zabbix-release.deb
apt-get update -y

log "Instalando Zabbix server, frontend, Apache conf e Agent 2..."
apt-get install "${APT_OPTS[@]}" zabbix-server-mysql zabbix-frontend-php zabbix-apache-conf zabbix-sql-scripts zabbix-agent2

log "Instalando plugins do Agent 2 (opcionais)..."
apt-get install "${APT_OPTS[@]}" zabbix-agent2-plugin-mongodb zabbix-agent2-plugin-mssql zabbix-agent2-plugin-postgresql \
  || log "Aviso: alguns plugins do Agent 2 não puderam ser instalados (opcionais)."

log "Iniciando banco de dados..."
systemctl enable --now mariadb
for i in $(seq 1 30); do
  if mysqladmin ping --silent; then break; fi
  sleep 2
done

log "Criando banco e usuário..."
DB_PASS="$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 20)"
mysql -uroot <<EOF
CREATE DATABASE IF NOT EXISTS zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;
CREATE USER IF NOT EXISTS 'zabbix'@'localhost' IDENTIFIED BY '${DB_PASS}';
ALTER USER 'zabbix'@'localhost' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON zabbix.* TO 'zabbix'@'localhost';
SET GLOBAL log_bin_trust_function_creators = 1;
FLUSH PRIVILEGES;
EOF

log "Importando schema inicial (pode demorar)..."
zcat /usr/share/zabbix/sql-scripts/mysql/server.sql.gz | \
  mysql --default-character-set=utf8mb4 -uzabbix -p"${DB_PASS}" zabbix

mysql -uroot -e "SET GLOBAL log_bin_trust_function_creators = 0;"

log "Ajustando fuso horário padrão do frontend..."
mysql -uroot zabbix -e "UPDATE config SET default_timezone='${TIMEZONE}';" 2>/dev/null \
  || log "Aviso: não foi possível ajustar o fuso do frontend (ajuste em Administration > General > GUI)."

log "Configurando Zabbix server..."
CONF=/etc/zabbix/zabbix_server.conf
sed -i '/^DBPassword=/d;/^# DBPassword=/d' "$CONF"
echo "DBPassword=${DB_PASS}" >> "$CONF"
if command -v fping >/dev/null 2>&1; then
  sed -i '/^FpingLocation=/d;/^# FpingLocation=/d' "$CONF"
  echo "FpingLocation=$(command -v fping)" >> "$CONF"
fi

log "Salvando credenciais em /root/zabbix.creds..."
cat > /root/zabbix.creds <<EOF
Zabbix 8.0 LTS
Banco: zabbix
Usuário do banco: zabbix
Senha do banco: ${DB_PASS}
Web UI: http://<IP>/zabbix
Login padrão: Admin / zabbix
EOF
chmod 600 /root/zabbix.creds

log "Iniciando serviços..."
systemctl restart zabbix-server zabbix-agent2 apache2
systemctl enable zabbix-server zabbix-agent2 apache2

log "Configurando mensagem de login..."
cat > /etc/profile.d/00_lxc-details.sh <<'MOTD_EOF'
#!/bin/bash
[[ $- != *i* ]] && return

GN=$'\e[1;33m'
GR=$'\e[32m'
GB=$'\e[1;92m'
RS=$'\e[0m'

OS_NAME=$(. /etc/os-release && echo "$PRETTY_NAME")
HOST=$(hostname)
IP=$(hostname -I | awk '{print $1}')

echo -e "\n${GB}Zabbix 8.0 LTS LXC Container${RS}"
echo -e "    🌐   ${GN}Provided by: ${GR}pns7 ${GN}| GitHub: ${GR}https://github.com/pns7/proxmox-scripts${RS}"
echo ""
echo -e "    🖥️   ${GN}OS: ${GR}${OS_NAME}${RS}"
echo -e "    🏠   ${GN}Hostname: ${GR}${HOST}${RS}"
echo -e "    💡   ${GN}IP Address: ${GR}${IP}${RS}"
echo -e "    🌍   ${GN}Web: ${GR}http://${IP}/zabbix${RS}"
echo -e "    🔑   ${GN}Credenciais DB: ${GR}cat /root/zabbix.creds${RS}"
MOTD_EOF
chmod +x /etc/profile.d/00_lxc-details.sh
: > /etc/motd

log "Limpando..."
apt-get autoremove -y
apt-get clean

log "Concluído."
