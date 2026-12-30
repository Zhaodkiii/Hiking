"""Small, repeatable outdoor profile illustrations for synthetic accounts."""

from io import BytesIO
from random import Random

from PIL import Image, ImageDraw


def portrait(seed):
    rng = Random(seed)
    sky, ridge, forest = rng.choice(
        [
            ("#ABDDEB", "#598BA8", "#153F54"),
            ("#FFC99B", "#C47762", "#4C364C"),
            ("#B7DECB", "#5A9F90", "#194B44"),
            ("#E0D7FF", "#8686BA", "#30375E"),
        ]
    )
    image = Image.new("RGB", (512, 512), sky)
    draw = ImageDraw.Draw(image)
    x, y = rng.randint(110, 395), rng.randint(100, 185)
    draw.ellipse((x - 53, y - 53, x + 53, y + 53), fill="#FFF3C5")
    for x in (110, 345):
        y = rng.randint(130, 250)
        draw.polygon([(x - 310, 512), (x, y), (x + 310, 512)], fill=ridge)
        draw.polygon([(x - 49, y + 60), (x, y), (x + 52, y + 65), (x, y + 39)], fill="#FFFAF0")
    draw.ellipse((-90, 333, 610, 710), fill=forest)
    for x in (95, 145, 380):
        y = rng.randint(205, 290)
        draw.polygon([(x - 46, 395), (x, y), (x + 46, 395)], fill=forest)
    coat = rng.choice(["#F8C444", "#F27246", "#75D4EB", "#EF879F"])
    draw.rounded_rectangle((185, 255, 327, 470), 57, fill=coat)
    draw.ellipse((201, 177, 311, 286), fill="#402F33")
    draw.pieslice((193, 160, 319, 282), 180, 360, fill=coat)
    draw.rounded_rectangle((204, 279, 308, 429), 32, fill=forest, outline="#FFF3C5", width=6)
    draw.rounded_rectangle((226, 348, 286, 403), 10, fill=ridge)
    out = BytesIO()
    image.save(out, format="JPEG", quality=88)
    return out.getvalue()
