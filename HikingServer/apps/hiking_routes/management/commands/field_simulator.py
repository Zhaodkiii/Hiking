import fcntl
import logging
import signal
from datetime import timedelta
from threading import Event, Thread
from time import monotonic

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db import close_old_connections, connections
from django.db.models import Q
from django.utils.timezone import now

from hiking_routes.models import FieldSimulation, TeamSimulation
from simulator.client import BackgroundMobile, Rejected
from simulator.scene import Scene, cleanup
from simulator.team import serve_team

log = logging.getLogger(__name__)


def serve(pk, origin, stop):
    api = BackgroundMobile(origin)
    rows = FieldSimulation.objects.filter(pk=pk)
    active = None
    try:
        while not stop.is_set():
            close_old_connections()
            config = rows.select_related("destination__active_boundary").get()
            dest = config.destination
            current = rows.filter(generation=config.generation)
            try:
                api.drain()
                if config.sessions:
                    cleanup(config, api)
                if not config.enabled:
                    current.update(heartbeat=now(), message="")
                    return
                if (
                    dest.status != "published"
                    or not dest.active_boundary
                    or dest.active_boundary.quality != "verified"
                ):
                    current.update(message="请先发布地点并核验边界", heartbeat=now())
                    return
                current.update(message="正在准备账号和线路", heartbeat=now())
                active = Scene(config, api)
                checked = 0

                def cancelled(current=current, boundary_id=dest.active_boundary_id):
                    nonlocal checked
                    if stop.is_set():
                        return True
                    if monotonic() < checked:
                        return False
                    checked = monotonic() + 1
                    return not current.filter(
                        enabled=True,
                        destination__status="published",
                        destination__active_boundary_id=boundary_id,
                    ).exists()

                active.populate(cancelled)
                while not cancelled() and now() - active.started < timedelta(hours=23):
                    active.tick(cancelled)
                    current.update(heartbeat=now(), message=(active.status() + api.collect())[:250])
                    stop.wait(1)
                api.drain()
                cleanup(config, api)
                active = None
            except Exception as exc:  # noqa: BLE001 - isolate failures to this destination
                reason = str(exc) if isinstance(exc, Rejected) else type(exc).__name__
                log.warning("地点模拟 %s 将重试 %s", pk, reason)
                current.update(heartbeat=now(), message=f"重试中 · {reason}")
                stop.wait(12)
    finally:
        try:
            api.pool.shutdown(cancel_futures=True)
            if active:
                cleanup(active.config, api)
        finally:
            api.http.close()
            connections.close_all()


class Command(BaseCommand):
    help = "模拟本地测试地点的手机客户端"

    def add_arguments(self, parser):
        parser.add_argument("--port", type=int, default=18286)

    def handle(self, *args, **options):
        if not getattr(settings, "FIELD_SIMULATOR", False):
            raise CommandError("仅支持本地独立开发环境")
        origin = f"http://127.0.0.1:{options['port']}"
        stop = Event()
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, lambda *_: stop.set())
        folder = settings.BASE_DIR / "run"
        folder.mkdir(exist_ok=True)
        workers = {}
        with (folder / "field_simulator.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise CommandError("模拟器已启动")
            try:
                while not stop.is_set():
                    close_old_connections()
                    workers = {pk: t for pk, t in workers.items() if t.is_alive()}
                    pending = FieldSimulation.objects.filter(
                        Q(enabled=True) | ~Q(sessions=[]) | Q(message="等待清理")
                    )
                    for pk in pending.values_list("pk", flat=True):
                        if pk not in workers:
                            worker = Thread(target=serve, args=(pk, origin, stop))
                            workers[pk] = worker
                            worker.start()
                    teams = TeamSimulation.objects.filter(
                        Q(enabled=True) | ~Q(sessions=[]) | ~Q(enrolled=[]) | Q(message="等待清理")
                    )
                    for pk in teams.values_list("pk", flat=True):
                        if ("team", pk) not in workers:
                            worker = Thread(target=serve_team, args=(pk, origin, stop))
                            workers[("team", pk)] = worker
                            worker.start()
                    stop.wait(3)
            finally:
                stop.set()
                for worker in workers.values():
                    worker.join()
