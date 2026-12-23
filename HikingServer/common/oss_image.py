"""Server-selected, signed read variants for private images."""


def render_params(variant_pixels, quality, *, version=None, upscale=False):
    """Only callers with fixed, server-selected variants may sign these parameters."""
    if not 1 <= quality <= 100 or (variant_pixels is not None and not 1 <= variant_pixels <= 16384):
        raise ValueError("Invalid image variant")
    resize = ""
    if variant_pixels:
        resize = f"resize,l_{variant_pixels}" + (",limit_0" if upscale else "") + "/"
    params = {"x-oss-process": f"image/auto-orient,1/{resize}quality,Q_{quality}/format,jpg"}
    if version:
        params["versionId"] = version
    return params
