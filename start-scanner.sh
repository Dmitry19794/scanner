#!/bin/bash
# Запуск сканера с проверками

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

SCANNER_DIR="/home/argentum/scanner"
VENV_DIR="$SCANNER_DIR/venv"

echo -e "${BLUE}=== Starting GF Scanner ===${NC}\n"

# Проверка venv
if [ ! -d "$VENV_DIR" ]; then
    echo -e "${RED}✗ Virtual environment not found!${NC}"
    echo "Run: ./fix-venv.sh"
    exit 1
fi

# Проверка Python пакетов
echo -e "${YELLOW}Checking Python packages...${NC}"
source "$VENV_DIR/bin/activate"

if ! python3 -c "import fastapi" 2>/dev/null; then
    echo -e "${RED}✗ FastAPI not installed!${NC}"
    echo "Run: ./fix-venv.sh"
    exit 1
fi

echo -e "${GREEN}✓ Python packages OK${NC}\n"

# Проверка PostgreSQL
echo -e "${YELLOW}Checking PostgreSQL...${NC}"
if ! systemctl is-active --quiet postgresql; then
    echo -e "${YELLOW}Starting PostgreSQL...${NC}"
    sudo systemctl start postgresql
fi

if psql -U scanner -d scanner -c "SELECT 1" &>/dev/null; then
    echo -e "${GREEN}✓ PostgreSQL OK${NC}"
else
    echo -e "${RED}✗ PostgreSQL connection failed${NC}"
    echo "Run: sudo -u postgres psql"
    echo "  CREATE DATABASE scanner;"
    echo "  CREATE USER scanner WITH PASSWORD 'scanner';"
    echo "  GRANT ALL ON DATABASE scanner TO scanner;"
fi

# Проверка Redis
echo -e "\n${YELLOW}Checking Redis...${NC}"
if ! systemctl is-active --quiet redis-server; then
    echo -e "${YELLOW}Starting Redis...${NC}"
    sudo systemctl start redis-server
fi

if redis-cli ping &>/dev/null; then
    echo -e "${GREEN}✓ Redis OK${NC}"
else
    echo -e "${RED}✗ Redis connection failed${NC}"
    exit 1
fi

# Остановка старых процессов
echo -e "\n${YELLOW}Stopping old processes...${NC}"
sudo systemctl stop scanner-worker scanner-web 2>/dev/null || true
sleep 2

# Запуск сервисов
echo -e "\n${YELLOW}Starting services...${NC}"

echo -n "scanner-worker... "
sudo systemctl start scanner-worker
sleep 2
if systemctl is-active --quiet scanner-worker; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ failed${NC}"
    echo "Check logs: sudo journalctl -u scanner-worker -n 50"
fi

echo -n "scanner-web... "
sudo systemctl start scanner-web
sleep 2
if systemctl is-active --quiet scanner-web; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ failed${NC}"
    echo "Check logs: sudo journalctl -u scanner-web -n 50"
fi

# Проверка HTTP
echo -e "\n${YELLOW}Testing HTTP endpoint...${NC}"
sleep 3

if curl -s http://localhost:8000 > /dev/null; then
    echo -e "${GREEN}✓ Web panel responding${NC}"
else
    echo -e "${RED}✗ Web panel not responding${NC}"
    echo "Check logs:"
    echo "  tail -f $SCANNER_DIR/logs/web.log"
fi

# Показать статус
echo -e "\n${YELLOW}Service Status:${NC}"
systemctl status scanner-worker --no-pager -l | grep -A 3 "Active:"
systemctl status scanner-web --no-pager -l | grep -A 3 "Active:"

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   Scanner Started!                       ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

IP=$(hostname -I | awk '{print $1}')
echo -e "${YELLOW}Access web panel:${NC}"
echo -e "  ${GREEN}http://$IP:8000${NC}"
echo -e "  ${GREEN}http://localhost:8000${NC}"
echo ""
echo -e "${YELLOW}View logs:${NC}"
echo -e "  ${GREEN}sudo journalctl -u scanner-web -f${NC}"
echo -e "  ${GREEN}tail -f $SCANNER_DIR/logs/web.log${NC}"
echo ""
echo -e "${YELLOW}Stop services:${NC}"
echo -e "  ${GREEN}sudo systemctl stop scanner-worker scanner-web${NC}"