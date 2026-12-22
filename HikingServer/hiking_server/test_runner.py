"""Discover both source roots without importing models as apps.<name>."""
from django.conf import settings
from django.test.runner import DiscoverRunner


class HikingTestRunner(DiscoverRunner):
    def build_suite(self, test_labels=None, **kwargs):
        # unittest skips a source root without __init__.py during recursive discovery.
        labels = list(test_labels or ["."])
        if "." in labels:
            labels.append(str(settings.BASE_DIR / "apps"))
        return super().build_suite(labels, **kwargs)
