#!/usr/bin/env python3
from fastapi import FastAPI, WebSocket, WebSocketDisconnect, HTTPException, UploadFile, File, Form
from fastapi.responses import HTMLResponse
from pydantic import BaseModel
from typing import List, Optional
import asyncio
import json
import redis.asyncio as aioredis
import psycopg2
from psycopg2.extras import RealDictCursor
from datetime import datetime

REDIS_URL = "redis://localhost:6379/0"
POSTGRES_DSN = "postgresql://scanner:scanner@localhost/scanner"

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

app = FastAPI(title="GF Scanner Dashboard")
active_connections: List[WebSocket] = []

def get_db():
    return psycopg2.connect(POSTGRES_DSN, cursor_factory=RealDictCursor)

@app.get("/")
async def root():
    return HTMLResponse(HTML_DASHBOARD)

@app.post("/api/scan/start")
async def start_scan(request: ScanRequest):
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(
                """INSERT INTO scans (target, status, started_at) 
                VALUES (%s, %s, NOW()) RETURNING id, target, status, started_at""",
                (request.target, 'queued')
            )
            result = cur.fetchone()
            conn.commit()
    
    redis_client = await aioredis.from_url(REDIS_URL)
    # ИЗМЕНЕНО: publish → lpush
    await redis_client.lpush('scan_queue', json.dumps({
        'scan_id': result['id'],
        'target': request.target,
        'ports': request.ports,
        'proxy_http': request.proxy_http,
        'proxy_socks5': request.proxy_socks5
    }))
    await redis_client.aclose()
    
    return ScanResponse(
        scan_id=result['id'],
        target=result['target'],
        status=result['status'],
        started_at=result['started_at']
    )

@app.post("/api/scan/{scan_id}/stop")
async def stop_scan(scan_id: int):
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE scans SET status = 'stopped' WHERE id = %s",
                (scan_id,)
            )
            conn.commit()
    
    redis_client = await aioredis.from_url(REDIS_URL)
    await redis_client.publish('scan_control', json.dumps({
        'scan_id': scan_id,
        'action': 'stop'
    }))
    await redis_client.aclose()
    
    return {"status": "stopped"}

@app.post("/api/scan/batch")
async def start_batch_scan(
    targets_file: UploadFile = File(None),
    ports_file: UploadFile = File(None),
    proxies_file: UploadFile = File(None),
    targets_text: str = Form(None),
    ports_text: str = Form(None),
    proxies_text: str = Form(None)
):
    targets = []
    ports = ["80", "443"]
    proxies = []
    
    if targets_file:
        content = await targets_file.read()
        targets = [line.strip() for line in content.decode().splitlines() if line.strip()]
    elif targets_text:
        targets = [line.strip() for line in targets_text.splitlines() if line.strip()]
    
    if ports_file:
        content = await ports_file.read()
        ports = [line.strip() for line in content.decode().splitlines() if line.strip()]
    elif ports_text:
        ports = [p.strip() for p in ports_text.split(',') if p.strip()]
    
    if proxies_file:
        content = await proxies_file.read()
        proxies = [line.strip() for line in content.decode().splitlines() if line.strip()]
    elif proxies_text:
        proxies = [line.strip() for line in proxies_text.splitlines() if line.strip()]
    
    scan_ids = []
    redis_client = await aioredis.from_url(REDIS_URL)
    
    for target in targets:
        with get_db() as conn:
            with conn.cursor() as cur:
                cur.execute(
                    """INSERT INTO scans (target, status, started_at) 
                    VALUES (%s, %s, NOW()) RETURNING id""",
                    (target, 'queued')
                )
                scan_id = cur.fetchone()['id']
                conn.commit()
        
        proxy = proxies[0] if proxies else None
        
        # ИЗМЕНЕНО: publish → lpush
        await redis_client.lpush('scan_queue', json.dumps({
            'scan_id': scan_id,
            'target': target,
            'ports': ports,
            'proxy_http': proxy if proxy and proxy.startswith('http') else None,
            'proxy_socks5': proxy if proxy and proxy.startswith('socks') else None
        }))
        
        scan_ids.append(scan_id)
    
    await redis_client.aclose()
    
    return {"scan_ids": scan_ids, "count": len(scan_ids)}

@app.get("/api/scans")
async def list_scans(limit: int = 50):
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
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT * FROM scans WHERE id = %s", (scan_id,))
            scan = cur.fetchone()
            
            if not scan:
                raise HTTPException(status_code=404, detail="Scan not found")
            
            cur.execute(
                """SELECT stage, severity, COUNT(*) as count 
                FROM results WHERE scan_id = %s 
                GROUP BY stage, severity""",
                (scan_id,)
            )
            breakdown = cur.fetchall()
            
            cur.execute(
                """SELECT ip, port, stage, severity, data, created_at 
                FROM results WHERE scan_id = %s 
                ORDER BY created_at DESC LIMIT 100""",
                (scan_id,)
            )
            recent = cur.fetchall()
            
            return {'scan': scan, 'breakdown': breakdown, 'recent': recent}

@app.get("/api/stats/overview")
async def stats_overview():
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
            result = cur.fetchone()
            return result if result else {
                'total_scans': 0, 'running': 0, 'completed': 0,
                'failed': 0, 'critical_vulns': 0, 'brute_success': 0
            }

@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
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
        await redis_client.aclose()

HTML_DASHBOARD = """
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>GF Scanner</title>
    <script src="https://cdn.tailwindcss.com"></script>
</head>
<body class="bg-gray-900 text-gray-100">
    <div class="container mx-auto p-4">
        <div class="flex justify-between items-center mb-6">
            <h1 class="text-3xl font-bold text-blue-400">🎯 GF Scanner</h1>
            <div class="bg-gray-800 px-3 py-1 rounded">
                <span id="ws-status" class="text-green-400">● Connected</span>
            </div>
        </div>

        <div class="grid grid-cols-2 md:grid-cols-6 gap-3 mb-6">
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Total</div><div class="text-xl font-bold" id="stat-total">0</div></div>
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Running</div><div class="text-xl font-bold text-yellow-400" id="stat-running">0</div></div>
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Done</div><div class="text-xl font-bold text-green-400" id="stat-completed">0</div></div>
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Failed</div><div class="text-xl font-bold text-red-400" id="stat-failed">0</div></div>
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Critical</div><div class="text-xl font-bold text-red-500" id="stat-critical">0</div></div>
            <div class="bg-gray-800 p-3 rounded"><div class="text-xs text-gray-400">Brute</div><div class="text-xl font-bold text-purple-400" id="stat-brute">0</div></div>
        </div>

        <div class="bg-gray-800 p-4 rounded mb-6">
            <h2 class="text-xl font-bold mb-3">🚀 Scan</h2>
            <div class="flex gap-2 mb-3">
                <button onclick="showTab('single')" id="tab-single" class="px-3 py-1 bg-blue-600 rounded text-sm">Single</button>
                <button onclick="showTab('batch')" id="tab-batch" class="px-3 py-1 bg-gray-700 rounded text-sm">Batch</button>
            </div>
            
            <div id="single-tab">
                <div class="grid grid-cols-1 md:grid-cols-2 gap-3">
                    <input type="text" id="target" placeholder="45.33.32.0/24" class="bg-gray-700 px-3 py-2 rounded text-sm">
                    <input type="text" id="ports" value="80,443" class="bg-gray-700 px-3 py-2 rounded text-sm">
                    <input type="text" id="proxy-http" placeholder="http://proxy:port" class="bg-gray-700 px-3 py-2 rounded text-sm">
                    <input type="text" id="proxy-socks5" placeholder="socks5://proxy:port" class="bg-gray-700 px-3 py-2 rounded text-sm">
                    <button onclick="startScan()" class="md:col-span-2 bg-blue-600 px-4 py-2 rounded font-bold">START</button>
                </div>
            </div>
            
            <div id="batch-tab" class="hidden">
                <div class="grid grid-cols-3 gap-3 mb-3">
                    <div><input type="file" id="targets-file" class="text-xs bg-gray-700 p-2 rounded w-full"><div class="text-xs text-gray-500">Targets</div></div>
                    <div><input type="file" id="ports-file" class="text-xs bg-gray-700 p-2 rounded w-full"><div class="text-xs text-gray-500">Ports</div></div>
                    <div><input type="file" id="proxies-file" class="text-xs bg-gray-700 p-2 rounded w-full"><div class="text-xs text-gray-500">Proxies</div></div>
                </div>
                <textarea id="targets-text" rows="2" placeholder="Targets (one per line)" class="w-full bg-gray-700 px-3 py-2 rounded mb-2 text-sm"></textarea>
                <button onclick="startBatch()" class="w-full bg-green-600 px-4 py-2 rounded font-bold">START BATCH</button>
            </div>
        </div>

        <div class="bg-gray-800 p-4 rounded mb-6">
            <h2 class="text-xl font-bold mb-3">📊 Active Scans</h2>
            <div id="active-scans" class="space-y-2"></div>
        </div>

        <div class="bg-gray-800 p-4 rounded">
            <h2 class="text-xl font-bold mb-3">📡 Live Log</h2>
            <div id="live-log" class="bg-black p-3 rounded max-h-96 overflow-y-auto font-mono text-xs"></div>
        </div>
    </div>

    <script>
        let ws;
        const scans = new Map();

        function showTab(t) {
            document.getElementById('single-tab').classList.toggle('hidden', t !== 'single');
            document.getElementById('batch-tab').classList.toggle('hidden', t !== 'batch');
            document.getElementById('tab-single').className = t === 'single' ? 'px-3 py-1 bg-blue-600 rounded text-sm' : 'px-3 py-1 bg-gray-700 rounded text-sm';
            document.getElementById('tab-batch').className = t === 'batch' ? 'px-3 py-1 bg-blue-600 rounded text-sm' : 'px-3 py-1 bg-gray-700 rounded text-sm';
        }

        function connectWS() {
            ws = new WebSocket(`ws://${window.location.host}/ws`);
            ws.onopen = () => document.getElementById('ws-status').textContent = '● Connected';
            ws.onclose = () => { document.getElementById('ws-status').textContent = '● Disconnected'; setTimeout(connectWS, 3000); };
            ws.onmessage = (e) => {
                const d = JSON.parse(e.data);
                if (!scans.has(d.scan_id)) scans.set(d.scan_id, {});
                scans.get(d.scan_id)[d.stage] = d.count;
                renderScans();
                addLog(d);
            };
        }

        function renderScans() {
            const c = document.getElementById('active-scans');
            if (scans.size === 0) { c.innerHTML = '<p class="text-gray-500 text-sm">No active scans</p>'; return; }
            c.innerHTML = '';
            for (const [id, stages] of scans.entries()) {
                const div = document.createElement('div');
                div.className = 'bg-gray-700 p-2 rounded flex justify-between items-center';
                const progress = Object.entries(stages).map(([s, n]) => `<span class="text-xs px-2 py-1 bg-gray-600 rounded mr-1">${s}:${n}</span>`).join('');
                div.innerHTML = `<span class="font-bold text-sm">Scan #${id}</span><div>${progress}<button onclick="stopScan(${id})" class="ml-2 bg-red-600 px-2 py-1 rounded text-xs">STOP</button></div>`;
                c.appendChild(div);
            }
        }

        function addLog(d) {
            const log = document.getElementById('live-log');
            const line = document.createElement('div');
            line.className = 'text-green-400';
            line.textContent = `[${new Date().toLocaleTimeString()}] Scan #${d.scan_id} - ${d.stage}: ${d.count}`;
            log.insertBefore(line, log.firstChild);
            while (log.children.length > 100) log.removeChild(log.lastChild);
        }

        async function loadStats() {
            try {
                const r = await fetch('/api/stats/overview');
                const s = await r.json();
                document.getElementById('stat-total').textContent = s.total_scans || 0;
                document.getElementById('stat-running').textContent = s.running || 0;
                document.getElementById('stat-completed').textContent = s.completed || 0;
                document.getElementById('stat-failed').textContent = s.failed || 0;
                document.getElementById('stat-critical').textContent = s.critical_vulns || 0;
                document.getElementById('stat-brute').textContent = s.brute_success || 0;
            } catch(e) { console.error(e); }
        }

        async function startScan() {
            const target = document.getElementById('target').value.trim();
            if (!target) { alert('Enter target'); return; }
            const ports = document.getElementById('ports').value.split(',').map(p => p.trim()).filter(p => p);
            try {
                const r = await fetch('/api/scan/start', {
                    method: 'POST',
                    headers: {'Content-Type': 'application/json'},
                    body: JSON.stringify({
                        target,
                        ports: ports.length ? ports : null,
                        proxy_http: document.getElementById('proxy-http').value.trim() || null,
                        proxy_socks5: document.getElementById('proxy-socks5').value.trim() || null
                    })
                });
                if (r.ok) {
                    const d = await r.json();
                    alert(`Scan #${d.scan_id} started`);
                    document.getElementById('target').value = '';
                    loadStats();
                } else alert('Failed');
            } catch(e) { alert(e.message); }
        }

        async function stopScan(id) {
            try {
                await fetch(`/api/scan/${id}/stop`, {method: 'POST'});
                scans.delete(id);
                renderScans();
                loadStats();
            } catch(e) { console.error(e); }
        }

        async function startBatch() {
            const fd = new FormData();
            const tf = document.getElementById('targets-file').files[0];
            const pf = document.getElementById('ports-file').files[0];
            const xf = document.getElementById('proxies-file').files[0];
            const tt = document.getElementById('targets-text').value;
            if (tf) fd.append('targets_file', tf);
            if (pf) fd.append('ports_file', pf);
            if (xf) fd.append('proxies_file', xf);
            if (tt) fd.append('targets_text', tt);
            try {
                const r = await fetch('/api/scan/batch', {method: 'POST', body: fd});
                if (r.ok) {
                    const d = await r.json();
                    alert(`Started ${d.count} scans`);
                    loadStats();
                } else alert('Failed');
            } catch(e) { alert(e.message); }
        }

        connectWS();
        loadStats();
        setInterval(loadStats, 5000);
    </script>
</body>
</html>
"""

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)