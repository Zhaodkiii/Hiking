from django import forms
from django.contrib import admin, messages
from django.contrib.admin.helpers import ActionForm
from django.utils.html import format_html

from . import avatars
from .models import AvatarAsset, AvatarEvent


class ImmutableAdmin(admin.ModelAdmin):
    def has_add_permission(self, request):
        return False

    def has_delete_permission(self, request, obj=None):
        return False

    def get_readonly_fields(self, request, obj=None):
        return [field.name for field in self.model._meta.fields]


class ReviewActionForm(ActionForm):
    reason_code = forms.ChoiceField(
        label="操作原因",
        required=False,
        choices=(
            ("", "请选择原因"),
            ("APPROVED", "符合规范"),
            ("INAPPROPRIATE", "不适宜内容"),
            ("IMPERSONATION", "冒用他人身份"),
            ("SPAM", "广告营销"),
            ("OTHER", "其他违规"),
        ),
    )


@admin.register(AvatarAsset)
class AvatarAdmin(ImmutableAdmin):
    list_display = ("id", "user_id", "state", "reason", "created_at", "preview")
    list_filter = ("state", "cleaned")
    actions = ("approve", "reject", "take_down")
    action_form = ReviewActionForm
    fields = (
        "id",
        "user_id",
        "state",
        "created_at",
        "updated_at",
        "expires_at",
        "byte_count",
        "width",
        "reason",
        "preview",
        "history",
    )
    readonly_fields = fields
    list_per_page = 20

    def get_readonly_fields(self, request, obj=None):
        return self.fields

    def has_review_permission(self, request):
        return request.user.has_perm("accounts.review_avatar")

    def has_removal_permission(self, request):
        return request.user.has_perm("accounts.remove_avatar")

    def reason_for(self, request, approval=False):
        reason = request.POST.get("reason_code")
        choices = dict(ReviewActionForm.base_fields["reason_code"].choices)
        if reason and reason in choices and (reason == "APPROVED") == approval:
            return reason
        self.message_user(
            request, "请先选择与审核操作相符的原因。", level=messages.ERROR
        )
        return None

    @admin.display(description="状态记录")
    def history(self, asset):
        return " / ".join(
            f"{e.created_at:%Y-%m-%d %H:%M} {e.state} {e.reason}"
            for e in asset.avatarevent_set.order_by("created_at")
        )

    @admin.display(description="审核预览")
    def preview(self, asset):
        if asset.state in ("reviewing", "active"):
            try:
                return format_html(
                    '<img referrerpolicy="no-referrer" src="{}" width="144" alt="头像预览">',
                    avatars.sign(asset, "s512", 60),
                )
            except Exception:
                return "预览暂不可用"
        return "—"

    @admin.action(description="通过头像审核", permissions=["review"])
    def approve(self, request, queryset):
        if not (reason := self.reason_for(request, approval=True)):
            return
        for asset in queryset.filter(state="reviewing"):
            avatars.finish(asset, "reviewing", "active", request.user, reason)

    @admin.action(description="拒绝头像", permissions=["review"])
    def reject(self, request, queryset):
        if not (reason := self.reason_for(request)):
            return
        for asset in queryset.filter(state="reviewing"):
            avatars.finish(asset, "reviewing", "rejected", request.user, reason)

    @admin.action(description="下架当前头像并取消待审头像", permissions=["removal"])
    def take_down(self, request, queryset):
        if not (reason := self.reason_for(request)):
            return
        for asset in queryset.filter(state="active", user__isnull=False):
            avatars.remove(asset.user_id, request.user, asset.pk, reason)


@admin.register(AvatarEvent)
class AuditAdmin(ImmutableAdmin):
    list_display = ("asset_id", "state", "reason", "actor_id", "created_at")
    list_filter = ("state",)
