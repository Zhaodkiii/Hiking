function focusFrame(t){
 begin(true)
 let u=smooth(t/12),a=.12+.77*u,loc=point(a),z=1.48-.45*u
 const dx=Math.max(852-852*z,Math.min(0,426-z*loc.x)),dy=Math.max(1848-1848*z,Math.min(0,1060-z*loc.y))
 g.save();g.translate(dx,dy);g.scale(z,z);g.drawImage(A.ridge,0,0,852,1848)
 line(path,'#fffef9ab',8);line(path,'#ffffff',18,a,len);line(path,'#ff6219',11,a,len)
 let r=t%1.6/1.6
 dot(loc.x,loc.y,30+49*r,'rgba(255,255,255,'+((1-r)*.6)+')')
 shadow(.45);dot(loc.x,loc.y,27,'white');shadow(0);dot(loc.x,loc.y,19,G)
 g.restore()
 let wash=g.createLinearGradient(0,0,0,920);wash.addColorStop(0,'#f1fffa');wash.addColorStop(.42,'#effffaf9');wash.addColorStop(1,'#effffa00');box(0,0,W,920,0,wash)
 let title1=L(['金顶的雾','刚散，','一路走，','在路上'],['Still foggy','The sun’s','Hike and chat','OnTrail'])
 let title2=L(['散了吗？','出太阳了！','一路聊','山上的消息，路上就能看'],['at the top?','out now!','as you go.','Live updates from the trail.'])
 let cuts=[0,4.25,8.6,13.1,17]
 for(let j=0;j<4;j++){
 let p=ease((t-cuts[j]+(j==0?.75:0))/.63),q=smooth((t-cuts[j+1]+.45)/.45)
 if(p==0||q==1)continue
 g.save();g.globalAlpha=p*(1-q);g.translate(0,90*(1-p)-70*q)
 if(j<3){
 dot(74,113,12,G);txt(j==2?L('地点聊天','Local chat'):L('武功山  ·  记录中','Wugong  ·  Recording'),103,125,35,G)
 txt(title1[j],53,278,110,F,850);txt(title2[j],53,412,114,G,850)
 }else{
 txt(title1[j],426,266,130,F,900,'center');txt(title2[j],426,365,45,G,750,'center')
 }
 g.restore()}
 for(let i=0;i<5;i++){
 let p=ease((t-[.12,1.36,4.21,5.7,7.02][i])/.66),q=smooth((t-8.04)/.65)
 g.save();g.globalAlpha=1-q;comment(i,(i%2?159:54)+14*Math.cos(t+i),1290+i*133-626*smooth(t/8.3)-q*206,p,.85);g.restore()
 }
 if(t>8.38&&t<13.52){let p=ease((t-8.38)/.84),q=smooth((t-12.84)/.68);chat('chat',60,614+(1-p+q)*1310,732,t-8.64)}
 fade(1560,'#002f28')
 foot(L('地点互动需登录','Sign in to join the conversation.'))
 return C.toDataURL('image/jpeg',.94).split(',')[1]
}
