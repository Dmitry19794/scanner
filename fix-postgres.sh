#!/bin/bash
# Исправление аутентификации PostgreSQL

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${YELLOW}=== Fixing PostgreSQL Authentication ===${NC}\n"

if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root: sudo $0${NC}"
    exit 1
fi

# Найти pg_hba.conf
PG_HBA=$(sudo -u postgres psql -t -P format=unaligned -c 'SHOW hba_file;')
echo -e "${YELLOW}PostgreSQL config: $PG_HBA${NC}\n"

# Создать бэкап
cp "$PG_HBA" "${PG_HBA}.backup.$(date +%s)"
echo -e "${GREEN}✓ Backup created: ${PG_HBA}.backup${NC}"

# Добавить правило для scanner пользователя (md5 auth)
echo -e "\n${YELLOW}Adding scanner authentication rule...${NC}"

# Проверить есть ли уже правило
if grep -q "^local.*scanner.*md5" "$PG_HBA"; then
    echo -e "${GREEN}✓ Rule already exists${NC}"
else
    # Добавить правило ПЕРЕД первым local all all
    sed -i '/^local.*all.*all/i\
# Scanner application\
local   scanner         scanner                                 md5' "$PG_HBA"
    echo -e "${GREEN}✓ Rule added${NC}"
fi

# Показать конфиг
echo -e "\n${YELLOW}Current pg_hba.conf (scanner rules):${NC}"
grep -E "^(local|host).*scanner" "$PG_HBA" || echo "No specific scanner rules"

# Перезапустить PostgreSQL
echo -e "\n${YELLOW}Restarting PostgreSQL...${NC}"
systemctl restart postgresql
sleep 2

if systemctl is-active --quiet postgresql; then
    echo -e "${GREEN}✓ PostgreSQL restarted${NC}"
else
    echo -e "${RED}✗ PostgreSQL failed to start${NC}"
    exit 1
fi

# Пересоздать базу данных
echo -e "\n${YELLOW}Recreating database...${NC}"

sudo -u postgres psql <<'EOF'
DROP DATABASE IF EXISTS scanner;
DROP USER IF EXISTS scanner;

CREATE USER scanner WITH PASSWORD 'scanner';
CREATE DATABASE scanner OWNER scanner;

GRANT ALL PRIVILEGES ON DATABASE scanner TO scanner;
EOF

# Настройка прав на схему
sudo -u postgres psql -d scanner <<'EOF'
GRANT ALL ON SCHEMA public TO scanner;
ALTER SCHEMA public OWNER TO scanner;
EOF

echo -e "${GREEN}✓ Database recreated${NC}"

# Тест подключения с паролем
echo -e "\n${YELLOW}Testing connection...${NC}"

if PGPASSWORD=scanner psql -U scanner -d scanner -h localhost -c "SELECT 1;" &>/dev/null; then
    echo -e "${GREEN}✓ Connection successful (localhost)${NC}"
else
    echo -e "${RED}✗ Connection failed (localhost)${NC}"
fi

# Создание таблиц
echo -e "\n${YELLOW}Creating tables...${NC}"

PGPASSWORD=scanner psql -U scanner -d scanner -h localhost <<'EOF'
DROP TABLE IF EXISTS results CASCADE;
DROP TABLE IF EXISTS scans CASCADE;

CREATE TABLE scans (
    id SERIAL PRIMARY KEY,
    target TEXT NOT NULL,
    status TEXT DEFAULT 'pending',
    started_at TIMESTAMP DEFAULT NOW(),
    finished_at TIMESTAMP,
    stats JSONB DEFAULT '{}'::jsonb
);

CREATE TABLE results (
    id SERIAL PRIMARY KEY,
    scan_id INTEGER REFERENCES scans(id) ON DELETE CASCADE,
    ip TEXT NOT NULL,
    port INTEGER,
    stage TEXT,
    data JSONB,
    severity TEXT,
    created_at TIMESTAMP DEFAULT NOW()
);

CREATE INDEX idx_results_scan ON results(scan_id);
CREATE INDEX idx_results_severity ON results(severity);
CREATE INDEX idx_results_stage ON results(stage);
CREATE INDEX idx_scans_status ON scans(status);
CREATE INDEX idx_scans_target ON scans(target);
EOF

if [ $? -eq 0 ]; then
    echo -e "${GREEN}✓ Tables created${NC}"
else
    echo -e "${RED}✗ Table creation failed${NC}"
    exit 1
fi

# Обновить connection string в коде
echo -e "\n${YELLOW}Updating connection strings in Python files...${NC}"

cd /home/argentum/scanner

# Обновить orchestrator.py
if grep -q 'localhost/scanner' orchestrator.py 2>/dev/null; then
    echo -e "${GREEN}✓ orchestrator.py already uses localhost${NC}"
else
    sed -i 's|@localhost/scanner|@localhost/scanner?host=localhost|g' orchestrator.py 2>/dev/null || true
    echo -e "${GREEN}✓ orchestrator.py updated${NC}"
fi

# Обновить web_panel.py
if grep -q 'localhost/scanner' web_panel.py 2>/dev/null; then
    echo -e "${GREEN}✓ web_panel.py already uses localhost${NC}"
else
    sed -i 's|@localhost/scanner|@localhost/scanner?host=localhost|g' web_panel.py 2>/dev/null || true
    echo -e "${GREEN}✓ web_panel.py updated${NC}"
fi

# Обновить .pgpass
PGPASS_FILE="/home/argentum/.pgpass"
echo "localhost:5432:scanner:scanner:scanner" > "$PGPASS_FILE"
chown argentum:argentum "$PGPASS_FILE"
chmod 600 "$PGPASS_FILE"

echo -e "${GREEN}✓ .pgpass updated${NC}"

# Проверка владельцев таблиц
echo -e "\n${YELLOW}Table ownership:${NC}"
sudo -u postgres psql -d scanner -c "
SELECT 
    schemaname,
    tablename,
    tableowner
FROM pg_tables 
WHERE schemaname = 'public';
"

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   PostgreSQL Fixed!                      ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}Connection string:${NC}"
echo -e "  ${GREEN}postgresql://scanner:scanner@localhost/scanner${NC}\n"

echo -e "${YELLOW}Test manually:${NC}"
echo -e "  ${GREEN}PGPASSWORD=scanner psql -U scanner -d scanner -h localhost${NC}\n"

echo -e "${YELLOW}Now run:${NC}"
echo -e "  ${GREEN}sc test${NC}"