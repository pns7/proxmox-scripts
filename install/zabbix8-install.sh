#!/usr/bin/env bash
# Instalador Zabbix 8.0 LTS: MariaDB + Apache + Agent 2 (Debian 13)

set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive

log() { echo -e "\e[1;34m[zabbix]\e[0m $*"; }

log "Atualizando sistema e instalando dependências..."
apt-get update -y
apt-get upgrade -y
apt-get install -y wget curl ca-certificates gnupg fping locales openssl mariadb-server apache2

log "Configurando locale..."
sed -i 's/^# *|$en_US.UTF-8 UTF-8$|/\1/' /etc/locale.gen
sed -i 's/^# *|$pt_BR.UTF-8 UTF-8$|/\1/' /etc/locale.gen
locale-gen

log "Adicionando repositório Zabbix 8.0 LTS..."
wget -q https://repo.zabbix.com/zabbix/8.0/release/debian/pool/main/z/zabbix-release/zabbix-release_latest_8.0+debian13_all.deb -O /tmp/zabbix-release.deb
dpkg -i /tmp/zabbix-release.deb
rm -f /tmp/zabbix-release.deb
apt-get update -y

log "Instalando Zabbix server, frontend, Apache conf e Agent 2..."
apt-get install -y zabbix-server-mysql zabbix-frontend-php zabbix-apache-conf zabbix-sql-scripts zabbix-agent2

log "Instalando plugins do Agent 2..."
apt-get install -y zabbix-agent2-plugin-mongodb zabbix-agent2-plugin-mssql zabbix-agent2-plugin-postgresql \
  || log "Aviso: alguns plugins do Agent 2 não puderam ser instalados (opcionais)."

log "Iniciando banco de dados..."
systemctl enable --now mariadb
for i in {1..30}; do
  mysqladmin ping --silent && break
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

log "Configurando Zabbix server..."
if grep -qE '^\s*#?\s*DBPassword=' /etc/zabbix/zabbix_server.conf; then
  sed -i "s|^\s*#\?\s*DBPassword=.*|DBPassword=${DB_PASS}|" /etc/zabbix/zabbix_server.conf
else
  echo "DBPassword=${DB_PASS}" >> /etc/zabbix/zabbix_server.conf
fi

if command -v fping >/dev/null 2>&1; then
  sed -i "s|^\s*#\?\s*FpingLocation=.*|FpingLocation=$(command -v fping)|" /etc/zabbix/zabbix_server.conf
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

log "Limpando..."
apt-get autoremove -y
apt-get clean

log "Concluído."
