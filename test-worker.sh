#!/bin/bash
# Test worker manually with detailed diagnostics

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

SCANNER_DIR="/home/argentum/scanner"

cd "$SCANNER_DIR"

echo -e "${BLUE}=== Worker Diagnostics ===${NC}\n"

# Activate venv
echo -e "${YELLOW}Activating virtual environment...${NC}"
source venv/bin/activate

# Test 1: Python version
echo -e "\n${YELLOW}[1] Python version:${NC}"
python3 --version

# Test 2: Check files exist
echo -e "\n${YELLOW}[2] Checking files:${NC}"
for file in orchestrator.py worker.py web_panel.py; do
    if [ -f "$file" ]; then
        echo -e "  ${GREEN}✓${NC} $file"
    else
        echo -e "  ${RED}✗${NC} $file NOT FOUND"
    fi
done

# Test 3: Test imports individually
echo -e "\n${YELLOW}[3] Testing imports:${NC}"

echo -n "  asyncio... "
python3 -c "import asyncio; print('✓')" 2>&1

echo -n "  redis... "
python3 -c "import redis; print('✓')" 2>&1

echo -n "  redis.asyncio... "
python3 -c "import redis.asyncio; print('✓')" 2>&1

echo -n "  psycopg2... "
python3 -c "import psycopg2; print('✓')" 2>&1

# Test 4: Test orchestrator import
echo -e "\n${YELLOW}[4] Testing orchestrator import:${NC}"
python3 << 'PYEOF'
import sys
import traceback

try:
    from orchestrator import Config, Database, Scanner
    print("  ✓ orchestrator imported successfully")
    
    # Test Config
    config = Config()
    print(f"  ✓ Config created - base_dir: {config.base_dir}")
    
except Exception as e:
    print(f"  ✗ Error: {e}")
    traceback.print_exc()
    sys.exit(1)
PYEOF

# Test 5: Test database connection
echo -e "\n${YELLOW}[5] Testing database:${NC}"
python3 << 'PYEOF'
import sys
import traceback

try:
    from orchestrator import Config, Database
    
    config = Config()
    db = Database(config)
    print("  ✓ Database connection OK")
    
except Exception as e:
    print(f"  ✗ Database error: {e}")
    traceback.print_exc()
    sys.exit(1)
PYEOF

# Test 6: Test Redis connection
echo -e "\n${YELLOW}[6] Testing Redis:${NC}"
python3 << 'PYEOF'
import sys
try:
    import redis.asyncio as aioredis
    import asyncio
    
    async def test_redis():
        r = await aioredis.from_url("redis://localhost:6379/0", decode_responses=True)
        await r.ping()
        await r.close()
        return True
    
    asyncio.run(test_redis())
    print("  ✓ Redis connection OK")
    
except Exception as e:
    print(f"  ✗ Redis error: {e}")
    sys.exit(1)
PYEOF

# Test 7: Run worker for 5 seconds
echo -e "\n${YELLOW}[7] Starting worker (will run for 5 seconds):${NC}"
echo -e "${YELLOW}Press Ctrl+C to stop earlier${NC}\n"

timeout 5 python3 worker.py || {
    EXIT_CODE=$?
    if [ $EXIT_CODE -eq 124 ]; then
        echo -e "\n${GREEN}✓ Worker ran successfully for 5 seconds${NC}"
    else
        echo -e "\n${RED}✗ Worker exited with code $EXIT_CODE${NC}"
        echo -e "\n${YELLOW}Check error above for details${NC}"
        exit 1
    fi
}

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   All Tests Passed!                      ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}Worker is ready to run as service.${NC}"
echo -e "${YELLOW}Start it with:${NC}"
echo -e "  ${GREEN}sudo systemctl restart scanner-worker${NC}"
echo -e "  ${GREEN}sudo systemctl status scanner-worker${NC}"