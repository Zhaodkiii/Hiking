"""户外昵称库。昵称允许重名，账号身份由用户 ID 区分。"""

from secrets import choice

_PREFIXES = (
    "追风的", "听雨的", "看海的", "逐浪的", "寻山的",
    "踏雪的", "追光的", "观星的", "赏月的", "赶海的",
    "背包的", "露营的", "爬山的", "徒步的", "探路的",
    "远行的", "漫游的", "散步的", "拍照的", "看云的",
    "山谷里的", "松林里的", "竹林里的", "云海里的", "晨雾里的",
    "山顶的", "溪边的", "湖畔的", "林间的", "草原上的",
    "星空下的", "月光下的", "晚霞里的", "朝阳下的", "篝火旁的",
    "爱冒险的", "爱出发的", "慢悠悠的", "迷路的", "早起的",
)
_ANIMALS = (
    "小鹿", "松鼠", "小熊", "狐狸", "山雀",
    "雪豹", "野兔", "小狼", "浣熊", "土拨鼠",
    "刺猬", "熊猫", "山羊", "羚羊", "花栗鼠",
    "白鹭", "猎鹰", "喜鹊", "猫头鹰", "啄木鸟",
    "水獭", "河狸", "小马", "橘猫", "柴犬",
)
NICKNAMES = tuple(prefix + animal for prefix in _PREFIXES for animal in _ANIMALS)


def random_nickname():
    return choice(NICKNAMES)


def login_nickname(user):
    from .models import HikingProfile

    profile, _ = HikingProfile.objects.get_or_create(user=user)
    if profile.revision == 1 and profile.nickname == "徒步用户":
        # 仅补发未编辑的历史默认名，避免并发登录或资料保存时覆盖已写入的昵称。
        nickname = random_nickname()
        if HikingProfile.objects.filter(pk=profile.pk, revision=1, nickname="徒步用户").update(nickname=nickname):
            return nickname
        profile.refresh_from_db(fields=["nickname"])
    return profile.nickname
