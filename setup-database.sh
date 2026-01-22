#!/bin/bash
# Setup PostgreSQL database for scanner

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${YELLOW}=== Setting up PostgreSQL Database ===${NC}\n"

if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root: sudo $0${NC}"
    exit 1
fi

# Проверка что PostgreSQL запущен
if ! systemctl is-active --quiet postgresql; then
    echo -e "${YELLOW}Starting PostgreSQL...${NC}"
    systemctl start postgresql
    sleep 2
fi

echo -e "${YELLOW}Creating database and user...${NC}\n"

# Удаление старых если есть
sudo -u postgres psql <<'EOF' 2>/dev/null
DROP DATABASE IF EXISTS scanner;
DROP USER IF EXISTS scanner;
EOF

# Создание базы данных и пользователя
sudo -u postgres psql <<'EOF'
-- Создание пользователя
CREATE USER scanner WITH PASSWORD 'scanner';

-- Создание базы данных с владельцем scanner
CREATE DATABASE scanner OWNER scanner;

-- Предоставление прав
GRANT ALL PRIVILEGES ON DATABASE scanner TO scanner;
EOF

echo -e "${GREEN}✓ Database and user created${NC}"

# Подключение к базе для настройки прав на схему
sudo -u postgres psql -d scanner <<'EOF'
-- Права на схему public для scanner
GRANT ALL ON SCHEMA public TO scanner;

-- Передача владения схемой
ALTER SCHEMA public OWNER TO scanner;

-- Права по умолчанию для будущих объектов
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO scanner;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO scanner;
ALTER DEFAULT PRIVILEGES FOR USER postgres IN SCHEMA public GRANT ALL ON TABLES TO scanner;
ALTER DEFAULT PRIVILEGES FOR USER postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO scanner;

-- Проверка
SELECT 1 as test;
EOF

if [ $? -eq 0 ]; then
    echo -e "\n${GREEN}✓ Database created successfully${NC}\n"
else
    echo -e "\n${RED}✗ Database creation failed${NC}\n"
    exit 1
fi

# Тест подключения
echo -e "${YELLOW}Testing connection...${NC}"

if psql -U scanner -d scanner -c "SELECT 1;" 2>/dev/null | grep -q "1 row"; then
    echo -e "${GREEN}✓ Connection test passed${NC}\n"
else
    echo -e "${YELLOW}⚠ Direct connection failed, trying with password...${NC}"
    
    # Создание .pgpass для автоматической аутентификации
    PGPASS_FILE="/home/argentum/.pgpass"
    echo "localhost:5432:scanner:scanner:scanner" > "$PGPASS_FILE"
    chown argentum:argentum "$PGPASS_FILE"
    chmod 600 "$PGPASS_FILE"
    
    echo -e "${GREEN}✓ Created .pgpass file${NC}\n"
fi

# Инициализация таблиц
echo -e "${YELLOW}Creating tables...${NC}\n"

# Создание таблиц от имени пользователя scanner
PGPASSWORD=scanner psql -U scanner -d scanner <<'EOF'
-- Удаление старых таблиц если есть
DROP TABLE IF EXISTS results CASCADE;
DROP TABLE IF EXISTS scans CASCADE;

-- Таблица сканирований
CREATE TABLE scans (
    id SERIAL PRIMARY KEY,
    target TEXT NOT NULL,
    status TEXT DEFAULT 'pending',
    started_at TIMESTAMP DEFAULT NOW(),
    finished_at TIMESTAMP,
    stats JSONB DEFAULT '{}'::jsonb
);

-- Таблица результатов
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

-- Индексы для производительности
CREATE INDEX idx_results_scan ON results(scan_id);
CREATE INDEX idx_results_severity ON results(severity);
CREATE INDEX idx_results_stage ON results(stage);
CREATE INDEX idx_scans_status ON scans(status);
CREATE INDEX idx_scans_target ON scans(target);

-- Вывод информации о таблицах
SELECT 
    schemaname,
    tablename,
    tableowner
FROM pg_tables 
WHERE schemaname = 'public';
EOF

if [ $? -eq 0 ]; then
    echo -e "\n${GREEN}✓ Tables created successfully${NC}\n"
else
    echo -e "\n${RED}✗ Table creation failed${NC}\n"
    exit 1
fi

# Финальная проверка
echo -e "${YELLOW}Final verification...${NC}\n"

sudo -u postgres psql -d scanner -c "
SELECT 
    'Database: ' || current_database() as info
UNION ALL
SELECT 'User: ' || current_user
UNION ALL
SELECT 'Tables: ' || count(*)::text FROM information_schema.tables WHERE table_schema = 'public';
"

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   Database Setup Complete!               ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}Connection string:${NC}"
echo -e "  ${GREEN}postgresql://scanner:scanner@localhost/scanner${NC}\n"

echo -e "${YELLOW}Test connection:${NC}"
echo -e "  ${GREEN}psql -U scanner -d scanner${NC}\n"

echo -e "${YELLOW}Next: Restart scanner services${NC}"
echo -e "  ${GREEN}sudo systemctl restart scanner-worker scanner-web${NC}"