#!/bin/bash
# Check worker logs and diagnose issues

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

SCANNER_DIR="/home/argentum/scanner"

echo -e "${BLUE}=== Scanner Logs Diagnostics ===${NC}\n"

# Worker systemd logs
echo -e "${YELLOW}[Worker systemd logs - last 50 lines]${NC}"
echo "================================================"
sudo journalctl -u scanner-worker -n 50 --no-pager
echo ""

# Worker file logs
if [ -f "$SCANNER_DIR/logs/worker-error.log" ]; then
    echo -e "${YELLOW}[Worker error log - last 30 lines]${NC}"
    echo "================================================"
    tail -n 30 "$SCANNER_DIR/logs/worker-error.log"
    echo ""
fi

if [ -f "$SCANNER_DIR/logs/worker.log" ]; then
    echo -e "${YELLOW}[Worker log - last 30 lines]${NC}"
    echo "================================================"
    tail -n 30 "$SCANNER_DIR/logs/worker.log"
    echo ""
fi

# Web logs
if [ -f "$SCANNER_DIR/logs/web-error.log" ]; then
    echo -e "${YELLOW}[Web error log - last 20 lines]${NC}"
    echo "================================================"
    tail -n 20 "$SCANNER_DIR/logs/web-error.log"
    echo ""
fi

# Service status
echo -e "${YELLOW}[Service Status]${NC}"
echo "================================================"
echo -n "Worker: "
if systemctl is-active --quiet scanner-worker; then
    echo -e "${GREEN}running${NC}"
else
    echo -e "${RED}stopped/failed${NC}"
fi

echo -n "Web: "
if systemctl is-active --quiet scanner-web; then
    echo -e "${GREEN}running${NC}"
else
    echo -e "${RED}stopped/failed${NC}"
fi

echo ""

# Common errors check
echo -e "${YELLOW}[Common Issues Check]${NC}"
echo "================================================"

# Check Python imports
echo -n "Python imports... "
if "$SCANNER_DIR/venv/bin/python3" -c "
import orchestrator
import web_panel
import worker
" 2>/dev/null; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ Import errors found${NC}"
    "$SCANNER_DIR/venv/bin/python3" -c "
import orchestrator
import web_panel
import worker
" 2>&1 | head -10
fi

# Check database connection
echo -n "Database connection... "
if "$SCANNER_DIR/venv/bin/python3" -c "
import psycopg2
conn = psycopg2.connect('postgresql://scanner:scanner@localhost/scanner')
conn.close()
" 2>/dev/null; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ Cannot connect to database${NC}"
fi

# Check Redis connection
echo -n "Redis connection... "
if "$SCANNER_DIR/venv/bin/python3" -c "
import redis
r = redis.Redis(host='localhost', port=6379)
r.ping()
" 2>/dev/null; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ Cannot connect to Redis${NC}"
fi

echo ""

# Suggested fixes
echo -e "${YELLOW}[Suggested Actions]${NC}"
echo "================================================"

if ! systemctl is-active --quiet scanner-worker; then
    echo "1. Check worker errors above"
    echo "2. Try manual start: cd $SCANNER_DIR && source venv/bin/activate && python3 worker.py"
    echo "3. Fix database: sudo ./setup-database.sh"
    echo "4. Restart: sudo systemctl restart scanner-worker"
fi

echo ""
echo -e "${YELLOW}Real-time monitoring:${NC}"
echo "  sudo journalctl -u scanner-worker -f"
echo "  tail -f $SCANNER_DIR/logs/worker-error.log"