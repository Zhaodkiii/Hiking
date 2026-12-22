"""Carry request correlation across broker messages, retries and nested tasks."""

from celery.signals import before_task_publish, task_postrun, task_prerun

from common.request_context import request_id_var, task_id_var

HEADER = "hiking_request_id"


@before_task_publish.connect
def attach_request_id(headers=None, **kwargs):
    rid = request_id_var.get()
    if rid and headers is not None:
        headers.setdefault(HEADER, rid)


@task_prerun.connect
def enter_task(task, task_id, **kwargs):
    request = task.request
    rid = (request.headers or {}).get(HEADER)
    if not rid and request.is_eager:
        rid = request_id_var.get()
    request._log_context = (
        request_id_var.set(rid or request.root_id or task_id),
        task_id_var.set(task_id),
    )


@task_postrun.connect
def leave_task(task, **kwargs):
    tokens = vars(task.request).pop("_log_context", None)
    if tokens:
        request_id_var.reset(tokens[0])
        task_id_var.reset(tokens[1])
