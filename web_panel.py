#!/usr/bin/env python3
"""
Web Panel для отображения статистики сканирования в реальном времени
FastAPI + WebSocket + Redis PubSub
"""

from fastapi import FastAPI, WebSocket, WebSocketDisconnect, HTTPException
from fastapi.staticfiles import StaticFiles
from fastapi.responses import HTMLResponse
from pydantic import BaseModel
from typing import List, Optional
import asyncio
import json
import redis.asyncio as aioredis
import psycopg2
from psycopg2.extras import RealDictCursor
from datetime import datetime

# ===== CONFIG =====
REDIS_URL = "redis://localhost:6379/0"
POSTGRES_DSN = "postgresql://scanner:scanner@localhost/scanner"

# ===== MODELS =====
class ScanRequest(BaseModel):
    target: str
    ports: Optional[List[str]] = ["80", "443", "8080", "8443"]
    proxy_http: Optional[str] = None
    proxy_socks5: Optional[str] = None

class ScanResponse(BaseModel):
    scan_id: int
    target: str
    status: str
    started_at: datetime

# ===== APP =====
app = FastAPI(title="GF Scanner Dashboard")

# WebSocket connections
active_connections: List[WebSocket] = []

# ===== DATABASE =====
def get_db():
    return psycopg2.connect(POSTGRES_DSN, cursor_factory=RealDictCursor)

# ===== ENDPOINTS =====
@app.get("/")
async def root():
    """Главная страница с дашбордом"""
    return HTMLResponse(HTML_DASHBOARD)

@app.post("/api/scan/start", response_model=ScanResponse)
async def start_scan(request: ScanRequest):
    """Запуск нового сканирования"""
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """INSERT INTO scans (target, status, started_at) 
                VALUES (%s, %s, NOW()) RETURNING id, target, status, started_at""",
                (request.target, 'queued')
            )
            result = cur.fetchone()
            conn.commit()
    
    # Публикация задачи в Redis для воркеров
    redis_client = await aioredis.from_url(REDIS_URL)
    await redis_client.publish('scan_queue', json.dumps({
        'scan_id': result['id'],
        'target': request.target,
        'ports': request.ports,
        'proxy_http': request.proxy_http,
        'proxy_socks5': request.proxy_socks5
    }))
    await redis_client.close()
    
    return ScanResponse(
        scan_id=result['id'],
        target=result['target'],
        status=result['status'],
        started_at=result['started_at']
    )

@app.get("/api/scans")
async def list_scans(limit: int = 50):
    """Список всех сканирований"""
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """SELECT id, target, status, started_at, finished_at, stats 
                FROM scans ORDER BY started_at DESC LIMIT %s""",
                (limit,)
            )
            return cur.fetchall()

@app.get("/api/scan/{scan_id}")
async def get_scan(scan_id: int):
    """Детальная информация о сканировании"""
    with get_db() as conn:
        with conn.cursor() as cur:
            # Основная информация
            cur.execute(
                "SELECT * FROM scans WHERE id = %s",
                (scan_id,)
            )
            scan = cur.fetchone()
            
            if not scan:
                raise HTTPException(status_code=404, detail="Scan not found")
            
            # Результаты
            cur.execute(
                """SELECT stage, severity, COUNT(*) as count 
                FROM results WHERE scan_id = %s 
                GROUP BY stage, severity""",
                (scan_id,)
            )
            breakdown = cur.fetchall()
            
            # Последние результаты
            cur.execute(
                """SELECT ip, port, stage, severity, data, created_at 
                FROM results WHERE scan_id = %s 
                ORDER BY created_at DESC LIMIT 100""",
                (scan_id,)
            )
            recent = cur.fetchall()
            
            return {
                'scan': scan,
                'breakdown': breakdown,
                'recent': recent
            }

@app.get("/api/stats/overview")
async def stats_overview():
    """Общая статистика"""
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute("""
                SELECT 
                    COUNT(*) as total_scans,
                    COUNT(*) FILTER (WHERE status = 'running') as running,
                    COUNT(*) FILTER (WHERE status = 'completed') as completed,
                    COUNT(*) FILTER (WHERE status = 'failed') as failed,
                    (SELECT COUNT(*) FROM results WHERE severity = 'critical') as critical_vulns,
                    (SELECT COUNT(*) FROM results WHERE stage = 'brute') as brute_success
                FROM scans
            """)
            return cur.fetchone()

@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    """WebSocket для real-time обновлений"""
    await websocket.accept()
    active_connections.append(websocket)
    
    redis_client = await aioredis.from_url(REDIS_URL)
    pubsub = redis_client.pubsub()
    await pubsub.subscribe('scan_updates')
    
    try:
        while True:
            message = await pubsub.get_message(ignore_subscribe_messages=True, timeout=1.0)
            
            if message and message['type'] == 'message':
                data = message['data'].decode() if isinstance(message['data'], bytes) else message['data']
                await websocket.send_text(data)
            
            await asyncio.sleep(0.1)
            
    except WebSocketDisconnect:
        active_connections.remove(websocket)
        await pubsub.unsubscribe('scan_updates')
        await redis_client.close()

# ===== HTML DASHBOARD =====
HTML_DASHBOARD = """
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>GF Scanner Dashboard</title>
    <script src="https://cdn.tailwindcss.com"></script>
    <script src="https://cdn.jsdelivr.net/npm/chart.js"></script>
</head>
<body class="bg-gray-900 text-gray-100">
    <div class="container mx-auto p-6">
        <!-- Header -->
        <div class="flex justify-between items-center mb-8">
            <h1 class="text-4xl font-bold text-blue-400">🎯 GF Scanner</h1>
            <div class="flex gap-4">
                <div class="bg-gray-800 px-4 py-2 rounded">
                    <span class="text-gray-400">Status:</span>
                    <span id="connection-status" class="text-green-400 font-bold">● Connected</span>
                </div>
            </div>
        </div>

        <!-- Stats Cards -->
        <div class="grid grid-cols-1 md:grid-cols-4 gap-6 mb-8">
            <div class="bg-gray-800 p-6 rounded-lg shadow-lg">
                <div class="text-gray-400 text-sm mb-2">Total Scans</div>
                <div class="text-3xl font-bold" id="stat-total">0</div>
            </div>
            <div class="bg-gray-800 p-6 rounded-lg shadow-lg">
                <div class="text-gray-400 text-sm mb-2">Running</div>
                <div class="text-3xl font-bold text-yellow-400" id="stat-running">0</div>
            </div>
            <div class="bg-gray-800 p-6 rounded-lg shadow-lg">
                <div class="text-gray-400 text-sm mb-2">Critical Vulns</div>
                <div class="text-3xl font-bold text-red-400" id="stat-critical">0</div>
            </div>
            <div class="bg-gray-800 p-6 rounded-lg shadow-lg">
                <div class="text-gray-400 text-sm mb-2">Brute Success</div>
                <div class="text-3xl font-bold text-green-400" id="stat-brute">0</div>
            </div>
        </div>

        <!-- New Scan Form -->
        <div class="bg-gray-800 p-6 rounded-lg shadow-lg mb-8">
            <h2 class="text-2xl font-bold mb-4">Start New Scan</h2>
            <form id="scan-form" class="grid grid-cols-1 md:grid-cols-2 gap-4">
                <div>
                    <label class="block text-sm text-gray-400 mb-2">Target (IP/CIDR/Domain)</label>
                    <input type="text" id="target" placeholder="103.20.234.0/23" 
                           class="w-full bg-gray-700 px-4 py-2 rounded border border-gray-600 focus:border-blue-400 outline-none" required>
                </div>
                <div>
                    <label class="block text-sm text-gray-400 mb-2">Ports (comma-separated)</label>
                    <input type="text" id="ports" placeholder="80,443,8080,8443" 
                           class="w-full bg-gray-700 px-4 py-2 rounded border border-gray-600 focus:border-blue-400 outline-none">
                </div>
                <div>
                    <label class="block text-sm text-gray-400 mb-2">HTTP Proxy (optional)</label>
                    <input type="text" id="proxy-http" placeholder="http://user:pass@host:port" 
                           class="w-full bg-gray-700 px-4 py-2 rounded border border-gray-600 focus:border-blue-400 outline-none">
                </div>
                <div>
                    <label class="block text-sm text-gray-400 mb-2">SOCKS5 Proxy (optional)</label>
                    <input type="text" id="proxy-socks5" placeholder="socks5://host:port" 
                           class="w-full bg-gray-700 px-4 py-2 rounded border border-gray-600 focus:border-blue-400 outline-none">
                </div>
                <div class="md:col-span-2">
                    <button type="submit" class="w-full bg-blue-600 hover:bg-blue-700 px-6 py-3 rounded font-bold transition">
                        🚀 Start Scan
                    </button>
                </div>
            </form>
        </div>

        <!-- Active Scans -->
        <div class="bg-gray-800 p-6 rounded-lg shadow-lg mb-8">
            <h2 class="text-2xl font-bold mb-4">Active Scans</h2>
            <div id="active-scans" class="space-y-4"></div>
        </div>

        <!-- Recent Results -->
        <div class="bg-gray-800 p-6 rounded-lg shadow-lg">
            <h2 class="text-2xl font-bold mb-4">Live Results</h2>
            <div id="live-results" class="space-y-2 max-h-96 overflow-y-auto"></div>
        </div>
    </div>

    <script>
        let ws;
        const activeScans = new Map();

        // WebSocket connection
        function connectWebSocket() {
            ws = new WebSocket(`ws://${window.location.host}/ws`);
            
            ws.onopen = () => {
                document.getElementById('connection-status').textContent = '● Connected';
                document.getElementById('connection-status').className = 'text-green-400 font-bold';
            };
            
            ws.onclose = () => {
                document.getElementById('connection-status').textContent = '● Disconnected';
                document.getElementById('connection-status').className = 'text-red-400 font-bold';
                setTimeout(connectWebSocket, 3000);
            };
            
            ws.onmessage = (event) => {
                const data = JSON.parse(event.data);
                handleUpdate(data);
            };
        }

        // Handle real-time updates
        function handleUpdate(data) {
            const scanId = data.scan_id;
            const stage = data.stage;
            const count = data.count;
            
            if (!activeScans.has(scanId)) {
                activeScans.set(scanId, {});
            }
            
            activeScans.get(scanId)[stage] = count;
            renderActiveScans();
            
            // Add to live results
            addLiveResult(data);
        }

        // Render active scans
        function renderActiveScans() {
            const container = document.getElementById('active-scans');
            container.innerHTML = '';
            
            for (const [scanId, stages] of activeScans.entries()) {
                const div = document.createElement('div');
                div.className = 'bg-gray-700 p-4 rounded';
                
                const progress = Object.entries(stages)
                    .map(([stage, count]) => `<span class="text-sm">${stage}: ${count}</span>`)
                    .join(' | ');
                
                div.innerHTML = `
                    <div class="flex justify-between items-center">
                        <span class="font-bold">Scan #${scanId}</span>
                        <span class="text-sm text-gray-400">${progress}</span>
                    </div>
                `;
                
                container.appendChild(div);
            }
        }

        // Add live result
        function addLiveResult(data) {
            const container = document.getElementById('live-results');
            const div = document.createElement('div');
            div.className = 'bg-gray-700 p-3 rounded text-sm animate-pulse';
            
            const time = new Date().toLocaleTimeString();
            div.innerHTML = `
                <span class="text-gray-400">${time}</span> - 
                <span class="text-blue-400">Scan #${data.scan_id}</span> - 
                <span class="text-green-400">${data.stage}</span>: 
                <span class="font-bold">${data.count}</span>
            `;
            
            container.insertBefore(div, container.firstChild);
            
            // Keep only last 50
            while (container.children.length > 50) {
                container.removeChild(container.lastChild);
            }
        }

        // Load stats
        async function loadStats() {
            const response = await fetch('/api/stats/overview');
            const stats = await response.json();
            
            document.getElementById('stat-total').textContent = stats.total_scans;
            document.getElementById('stat-running').textContent = stats.running;
            document.getElementById('stat-critical').textContent = stats.critical_vulns;
            document.getElementById('stat-brute').textContent = stats.brute_success;
        }

        // Submit scan form
        document.getElementById('scan-form').addEventListener('submit', async (e) => {
            e.preventDefault();
            
            const target = document.getElementById('target').value;
            const ports = document.getElementById('ports').value.split(',').map(p => p.trim());
            const proxyHttp = document.getElementById('proxy-http').value || null;
            const proxySocks5 = document.getElementById('proxy-socks5').value || null;
            
            const response = await fetch('/api/scan/start', {
                method: 'POST',
                headers: {'Content-Type': 'application/json'},
                body: JSON.stringify({
                    target,
                    ports: ports.length > 0 ? ports : null,
                    proxy_http: proxyHttp,
                    proxy_socks5: proxySocks5
                })
            });
            
            if (response.ok) {
                const result = await response.json();
                alert(`Scan #${result.scan_id} started!`);
                document.getElementById('scan-form').reset();
                loadStats();
            }
        });

        // Initialize
        connectWebSocket();
        loadStats();
        setInterval(loadStats, 10000);
    </script>
</body>
</html>
"""

# ===== RUN =====
if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)