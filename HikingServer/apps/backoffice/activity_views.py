"""Private activity inspection and explicit, version-bound logical deletion."""
import gzip
import io
import json
from uuid import UUID, uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core import signing
from django.db import transaction
from django.db.models import Case, Exists, OuterRef, Q, Subquery, Value, When
from django.shortcuts import get_object_or_404
from rest_framework import serializers

from common.exceptions import APIError
from common.oss_direct import worker_bucket
from common.response import success_response
from hiking_records.activity_services import delete_activity, _lock_owner
from hiking_records.models import HikingActivity, HikingActivityRevision, CrewReplay
from hiking_records.storage import sign_get
from hiking_routes.models import Destination, FieldActor, TeamActor, RouteVersion, RouteVersionFile
from hiking_routes.services import operator_regions
from hiking_routes.views import ManagementJSONView, validated
from .audit import write_audit_log
from .hiking_views import authorized_places, require_action

ENV = {'settings': '本地开发', 'development': '本地开发', 'production': '生产', 'testing': '测试'}.get(
    settings.SETTINGS_MODULE.split('.')[-1], '开发' if settings.DEBUG else '未识别环境')
SALT = 'backoffice.activity.review'


def scoped(request):
    require_action(request, 'hiking:activities:view')
    qs = HikingActivity.objects.all()
    if operator_regions(request.user):
        qs = qs.filter(destination_id__in=authorized_places(request.user).values('uuid'))
    return qs


def annotated(qs):
    head = HikingActivityRevision.objects.filter(
        activity_id=OuterRef('pk'), kind='upsert').order_by('-revision')
    versions = RouteVersion.objects.filter(source_activity_id=OuterRef('pk')).order_by('-pk')
    return qs.select_related('owner').prefetch_related('uploads').annotate(
        title=Subquery(versions.values('title')[:1]),
        place=Subquery(Destination.objects.filter(uuid=OuterRef('destination_id')).values('name')[:1]),
        distance=Subquery(head.values('manifest__distance_m')[:1]),
        origin=Case(
            When(Exists(FieldActor.objects.filter(user_id=OuterRef('owner_id'))), then=Value('field')),
            When(Exists(TeamActor.objects.filter(user_id=OuterRef('owner_id'))), then=Value('team')),
            default=Value('unknown')),
        recorded=Subquery(head.values('manifest__track_metadata__source')[:1]),
        replay=Exists(CrewReplay.objects.filter(activity_id=OuterRef('pk'), revoked=False)),
    )


def summary(a):
    files = list(a.uploads.all())
    photos = sum(u.purpose == 'activity_photo' for u in files)
    source = a.origin
    if source == 'unknown' and a.recorded in ('phone_gps', 'gpx_import'):
        source = a.recorded
    return dict(id=a.uuid, owner=a.owner_id, title=a.title or a.activity_type or '未命名活动',
                place=a.place, destination=a.destination_id, distance=a.distance, source=source,
                status='deleted' if a.deleted_at else a.status, revision=a.sync_revision,
                created=a.created_at, updated=a.updated_at, started=a.started_at, ended=a.ended_at,
                live=a.live_at, active=bool(a.live_session or a.live_team_session), replay=a.replay,
                photos=photos, tracks=len(files)-photos, published=a.title is not None)


class Filters(serializers.Serializer):
    page = serializers.IntegerField(min_value=1, default=1)
    size = serializers.ChoiceField(choices=[10, 20, 50], default=20)
    q = serializers.CharField(required=False, allow_blank=True, max_length=120)
    source = serializers.ChoiceField(choices=['field', 'team', 'phone_gps', 'gpx_import', 'unknown'], required=False)
    status = serializers.ChoiceField(choices=['draft', 'recording', 'paused', 'finished', 'deleted'], required=False)
    start = serializers.DateField(required=False)
    end = serializers.DateField(required=False)


class Activities(ManagementJSONView):
    def get(self, request):
        qs = annotated(scoped(request))
        p = validated(Filters, request.query_params)
        if q := p.get('q'):
            condition = Q(title__icontains=q) | Q(place__icontains=q) | Q(activity_type__icontains=q)
            if q.isdecimal() and len(q) <= 18:
                condition |= Q(owner_id=int(q))
            try:
                condition |= Q(uuid=UUID(q))
            except ValueError:
                pass
            qs = qs.filter(condition)
        if source := p.get('source'):
            if source in ('field', 'team'):
                qs = qs.filter(origin=source)
            else:
                qs = qs.filter(origin='unknown')
                if source == 'unknown':
                    qs = qs.filter(Q(recorded__isnull=True) | ~Q(recorded__in=['phone_gps', 'gpx_import']))
                else:
                    qs = qs.filter(recorded=source)
        if status := p.get('status'):
            qs = qs.filter(deleted_at__isnull=False) if status == 'deleted' else qs.filter(
                deleted_at__isnull=True, status=status)
        if 'start' in p:
            qs = qs.filter(created_at__date__gte=p['start'])
        if 'end' in p:
            qs = qs.filter(created_at__date__lte=p['end'])
        offset = (p['page']-1)*p['size']
        rows = qs.order_by('-created_at', '-pk')[offset:offset+p['size']]
        return success_response(dict(environment=ENV, oss=settings.HIKING_OSS_ENV,
                                     can_clean=request.user.is_superuser, total=qs.count(),
                                     items=[summary(a) for a in rows]))


def audit(request, action, key):
    write_audit_log(request, action='hiking.activity.'+action, resource_type='hiking_activity',
                    resource_id=str(key))


class ActivityDetail(ManagementJSONView):
    def get(self, request, uid):
        a = get_object_or_404(annotated(scoped(request)), uuid=uid)
        audit(request, 'view', uid)
        files = []
        for u in a.uploads.select_related('file', 'activity'):
            url = None
            if not a.deleted_at and u.ready_at and u.purpose == 'activity_photo':
                try:
                    url = sign_get(u, preview_thumbnail=True, ttl=300)
                except (APIError, ValueError):
                    pass
            files.append(dict(id=u.uuid, purpose=u.purpose, ready=bool(u.ready_at),
                              size=u.size_bytes, created=u.created_at, url=url))
        return success_response(dict(**summary(a), files=files,
            versions=list(RouteVersion.objects.filter(source_activity=a).values('uuid', 'title', 'version_no')),
            history=list(a.revisions.order_by('-revision').values('revision', 'created_at', 'kind'))))


class ActivityTrack(ManagementJSONView):
    def get(self, request, uid, upload):
        a = get_object_or_404(scoped(request), uuid=uid, deleted_at=None)
        u = get_object_or_404(a.uploads.select_related('file', 'activity'), uuid=upload,
                              purpose='activity_track', ready_at__isnull=False)
        audit(request, 'track', uid)
        sign_get(u)  # Apply the same owner, environment and file-key checks as private downloads.
        limit = 4 * 1024 * 1024
        if u.size_bytes > limit:
            raise APIError('轨迹过大，无法在线预览')
        try:
            obj = worker_bucket(u.bucket).get_object(u.final_key, byte_range=(0, limit))
            raw = obj.read(limit+1)
            if len(raw) != u.size_bytes:
                raise ValueError
            with gzip.GzipFile(fileobj=io.BytesIO(raw)) as stream:
                unpacked = stream.read(4*limit+1)
            if len(unpacked) > 4*limit:
                raise ValueError
            data = json.loads(unpacked)
            if UUID(data['activity_id']) != uid:
                raise ValueError
            segments = []
            for segment in data['segments']:
                points = [(p['lat'], p['lon']) for p in segment['points']
                          if -90 <= p['lat'] <= 90 and -180 <= p['lon'] <= 180]
                if points:
                    segments.append(points[::max(1, len(points)//1500)] + [points[-1]])
        except Exception as exc:
            raise APIError('轨迹文件不可用或格式不支持', status_code=422) from exc
        return success_response({'segments': segments})


class Review(serializers.Serializer):
    ids = serializers.ListField(child=serializers.UUIDField(), min_length=1, max_length=50)
    token = serializers.CharField(required=False)
    confirm = serializers.CharField(required=False)


def impact(a):
    uploads = list(a.uploads.order_by('pk').values_list('pk', 'final_key', 'file_id', 'ready_at'))
    shared = RouteVersionFile.objects.filter(final_key__in=[u[1] for u in uploads]).exists()
    reason = ''
    if a.deleted_at:
        reason = '已删除'
    elif a.live_session or a.live_team_session or a.status not in ('draft', 'finished'):
        reason = '活动进行中'
    elif RouteVersion.objects.filter(source_activity=a).exists() or shared:
        reason = '存在发布版本或线路文件引用'
    return dict(id=str(a.uuid), owner=a.owner_id, revision=a.sync_revision, files=len(uploads),
                blocked=reason, updated=a.updated_at.isoformat(),
                replay=CrewReplay.objects.filter(activity=a, revoked=False).exists(),
                fingerprint=signing.Signer(salt=SALT).signature(str(uploads)))


class ActivityReview(ManagementJSONView):
    def post(self, request, execute=False):
        qs = scoped(request)
        if not request.user.is_superuser:
            raise APIError('仅超级管理员可清理', status_code=403)
        p = validated(Review, request.data)
        qs = qs.filter(uuid__in=p['ids']).order_by('owner_id', 'pk')
        with transaction.atomic():
            if execute:
                for owner in sorted(set(qs.values_list('owner_id', flat=True))):
                    _lock_owner(get_user_model().objects.get(pk=owner))
                qs = qs.select_for_update()
            rows = list(qs)
            if len(rows) != len(p['ids']):
                raise APIError('活动不存在、重复或超出管理范围')
            items = [impact(a) for a in rows]
            state = [request.user.pk, ENV, settings.HIKING_OSS_ENV, items]
            if not execute:
                return success_response(dict(items=items, token=signing.dumps(state, salt=SALT, compress=True)))
            try:
                preview = signing.loads(p.get('token', ''), salt=SALT, max_age=300)
            except signing.BadSignature:
                raise APIError('预览已失效，请重新预览')
            if preview != state or any(i['blocked'] for i in items) or p.get('confirm') != '确认清理':
                raise APIError('清理条件不满足，请重新核对活动', status_code=409)
            for a in rows:
                delete_activity(a.owner, a.uuid, a.sync_revision, str(uuid4()))
                CrewReplay.objects.filter(activity=a).update(revoked=True)
                audit(request, 'delete', a.uuid)
            return success_response(dict(count=len(rows)))
