from film import *
board=Image.new('RGB',(4*224,3*484),'#fff')
for i,(scene,times) in enumerate(zip('ABC',[[0,2,3.7,4.95],[0,1.45,3.15,4.96],[.4,2.3,3,4.6]])):
 for j,t in enumerate(times):board.paste(frame(scene,t).resize((222,480)),(224*j,484*i))
board.save(out/'review.jpg',quality=94)
