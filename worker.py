#!/usr/bin/env python3
"""
Worker daemon - слушает Redis queue и запускает сканирования
Запускается как systemd сервис и обрабатывает задачи из веб-панели
"""

import asyncio
import json
import logging
import signal
import sys
import traceback
from pathlib import Path

# Добавляем текущую директорию в PYTHONPATH
sys.path.insert(0, str(Path(__file__).parent))

# Настройка логирования СРАЗУ
log_dir = Path(__file__).parent / 'logs'
log_dir.mkdir(exist_ok=True)

logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s [%(levelname)s] %(name)s: %(message)s',
    handlers=[
        logging.FileHandler(log_dir / 'worker.log'),
        logging.StreamHandler()
    ]
)
logger = logging.getLogger('worker')

# Импорт модулей с проверкой ошибок
try:
    import redis.asyncio as aioredis
    logger.info("✓ redis.asyncio imported")
except ImportError as e:
    logger.error(f"✗ Failed to import redis: {e}")
    logger.error("Install: pip install redis")
    sys.exit(1)

try:
    from orchestrator import Config, Database, Scanner
    logger.info("✓ orchestrator imported")
except ImportError as e:
    logger.error(f"✗ Failed to import orchestrator: {e}")
    logger.error(f"Check that orchestrator.py exists in: {Path(__file__).parent}")
    logger.error(traceback.format_exc())
    sys.exit(1)
except Exception as e:
    logger.error(f"✗ Error loading orchestrator: {e}")
    logger.error(traceback.format_exc())
    sys.exit(1)

# Конфигурация
REDIS_URL = "redis://localhost:6379/0"
WORKER_ID = "worker-1"
MAX_CONCURRENT_SCANS = 3  # Максимум одновременных сканирований

class ScanWorker:
    """Воркер для обработки задач сканирования"""
    
    def __init__(self, worker_id: str = WORKER_ID):
        self.worker_id = worker_id
        self.config = Config()
        self.db = Database(self.config)
        self.redis = None
        self.pubsub = None
        self.active_scans = {}
        self.shutdown_event = asyncio.Event()
        
    async def connect_redis(self):
        """Подключение к Redis"""
        try:
            self.redis = await aioredis.from_url(REDIS_URL, decode_responses=True)
            self.pubsub = self.redis.pubsub()
            await self.pubsub.subscribe('scan_queue')
            logger.info(f"Worker {self.worker_id} connected to Redis")
            return True
        except Exception as e:
            logger.error(f"Failed to connect to Redis: {e}")
            return False
    
    async def disconnect_redis(self):
        """Отключение от Redis"""
        try:
            if self.pubsub:
                await self.pubsub.unsubscribe('scan_queue')
                await self.pubsub.close()
            if self.redis:
                await self.redis.close()
            logger.info("Disconnected from Redis")
        except Exception as e:
            logger.error(f"Error disconnecting from Redis: {e}")
    
    async def process_task(self, task: dict):
        """Обработка одной задачи сканирования"""
        scan_id = task.get('scan_id')
        target = task.get('target')
        
        if not target:
            logger.error(f"Task missing target: {task}")
            return
        
        try:
            logger.info(f"[{scan_id}] Starting scan of {target}")
            
            # Обновляем конфиг из задачи
            config = Config()
            
            if task.get('ports'):
                config.ports = task['ports']
            if task.get('proxy_http'):
                config.proxy_http = task['proxy_http']
            if task.get('proxy_socks5'):
                config.proxy_socks5 = task['proxy_socks5']
            if task.get('zmap_rate'):
                config.zmap_rate = task['zmap_rate']
            if task.get('httpx_threads'):
                config.httpx_threads = task['httpx_threads']
            
            # Создаём сканер и запускаем
            scanner = Scanner(config, self.db)
            result = await scanner.scan(target)
            
            logger.info(f"[{scan_id}] Scan completed: {result}")
            
            # Публикуем результат
            await self.redis.publish('scan_complete', json.dumps({
                'scan_id': scan_id,
                'status': 'completed',
                'result': result
            }))
            
        except Exception as e:
            logger.error(f"[{scan_id}] Scan failed: {e}", exc_info=True)
            
            # Обновляем статус в БД
            try:
                self.db.update_scan_status(scan_id, 'failed')
            except Exception as db_error:
                logger.error(f"Failed to update scan status: {db_error}")
            
            # Публикуем ошибку
            try:
                await self.redis.publish('scan_complete', json.dumps({
                    'scan_id': scan_id,
                    'status': 'failed',
                    'error': str(e)
                }))
            except Exception as pub_error:
                logger.error(f"Failed to publish error: {pub_error}")
    
    async def run(self):
        """Основной цикл воркера"""
        logger.info(f"Worker {self.worker_id} starting...")
        
        # Подключаемся к Redis
        if not await self.connect_redis():
            logger.error("Failed to start worker: Redis connection failed")
            return
        
        logger.info(f"Worker {self.worker_id} ready, waiting for tasks...")
        
        try:
            while not self.shutdown_event.is_set():
                try:
                    # Ждём сообщения из Redis с timeout
                    message = await asyncio.wait_for(
                        self.pubsub.get_message(ignore_subscribe_messages=True),
                        timeout=1.0
                    )
                    
                    if message and message['type'] == 'message':
                        try:
                            # Парсим задачу
                            task = json.loads(message['data'])
                            scan_id = task.get('scan_id', 'unknown')
                            
                            logger.info(f"Received task: scan_id={scan_id}, target={task.get('target')}")
                            
                            # Проверяем лимит одновременных сканирований
                            if len(self.active_scans) >= MAX_CONCURRENT_SCANS:
                                logger.warning(f"Max concurrent scans reached ({MAX_CONCURRENT_SCANS}), queuing task")
                                # В реальной системе тут нужно положить задачу обратно в очередь
                                continue
                            
                            # Запускаем задачу асинхронно
                            task_coro = self.process_task(task)
                            task_obj = asyncio.create_task(task_coro)
                            
                            # Сохраняем в активные задачи
                            self.active_scans[scan_id] = task_obj
                            
                            # Удаляем из активных при завершении
                            def cleanup(scan_id):
                                if scan_id in self.active_scans:
                                    del self.active_scans[scan_id]
                            
                            task_obj.add_done_callback(lambda _: cleanup(scan_id))
                            
                        except json.JSONDecodeError as e:
                            logger.error(f"Failed to parse task: {e}")
                        except Exception as e:
                            logger.error(f"Error processing message: {e}", exc_info=True)
                    
                except asyncio.TimeoutError:
                    # Timeout - это нормально, просто продолжаем
                    pass
                except Exception as e:
                    logger.error(f"Error in message loop: {e}", exc_info=True)
                    await asyncio.sleep(5)  # Wait before retry
                
                # Небольшая пауза между итерациями
                await asyncio.sleep(0.1)
        
        except asyncio.CancelledError:
            logger.info("Worker received shutdown signal")
        
        finally:
            # Ждём завершения активных задач
            if self.active_scans:
                logger.info(f"Waiting for {len(self.active_scans)} active scans to complete...")
                await asyncio.gather(*self.active_scans.values(), return_exceptions=True)
            
            # Отключаемся от Redis
            await self.disconnect_redis()
            
            logger.info(f"Worker {self.worker_id} stopped")
    
    def shutdown(self):
        """Graceful shutdown"""
        logger.info("Initiating graceful shutdown...")
        self.shutdown_event.set()

# Глобальный воркер для обработки сигналов
worker = None

def signal_handler(signum, frame):
    """Обработчик сигналов для graceful shutdown"""
    global worker
    if worker:
        logger.info(f"Received signal {signum}, shutting down...")
        worker.shutdown()

async def main():
    """Главная функция"""
    global worker
    
    logger.info("="*60)
    logger.info("Starting GF Scanner Worker...")
    logger.info(f"Python version: {sys.version}")
    logger.info(f"Working directory: {Path.cwd()}")
    logger.info(f"Script location: {Path(__file__).parent}")
    logger.info("="*60)
    
    # Проверка Config
    try:
        logger.info("Testing Config initialization...")
        test_config = Config()
        logger.info(f"✓ Config OK - base_dir: {test_config.base_dir}")
    except Exception as e:
        logger.error(f"✗ Config initialization failed: {e}")
        logger.error(traceback.format_exc())
        return
    
    # Проверка Database
    try:
        logger.info("Testing Database connection...")
        test_db = Database(test_config)
        logger.info("✓ Database connection OK")
    except Exception as e:
        logger.error(f"✗ Database connection failed: {e}")
        logger.error(traceback.format_exc())
        logger.error("Check PostgreSQL connection string and credentials")
        return
    
    # Регистрируем обработчики сигналов
    signal.signal(signal.SIGINT, signal_handler)
    signal.signal(signal.SIGTERM, signal_handler)
    
    # Создаём и запускаем воркер
    worker = ScanWorker()
    
    try:
        await worker.run()
    except Exception as e:
        logger.error(f"Worker crashed: {e}")
        logger.error(traceback.format_exc())
        sys.exit(1)

if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        logger.info("Worker stopped by user (Ctrl+C)")
        sys.exit(0)
    except Exception as e:
        logger.error(f"Fatal error: {e}")
        logger.error(traceback.format_exc())
        sys.exit(1)