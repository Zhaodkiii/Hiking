from PIL import Image
import numpy as np
y=np.arange(1920)
a=np.clip((510-y)/410,0,1)*.81+np.clip((y-1510)/350,0,1)*.81
mask=Image.fromarray(np.uint8(255*(a*a*(3-2*a)))[:,None]).resize((886,1920))
def shade(image):
 image.paste((1,47,37),(0,0,886,1920),mask)
 return image
