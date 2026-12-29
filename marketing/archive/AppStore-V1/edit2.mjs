import{execFileSync as run}from'node:child_process'
const lang=process.argv[2],en=lang=='en',cmd=['-loglevel','error','-y','-filter_complex_threads','3'],filters=[]
const parts=[['v',6.8,6],['f',1.45,5],['v',en?24.5:25.4,3.6],['v',en?32.65:38.15,3.1],['f',en?19.75:15.25,5],['f',en?35.5:29.9,5.3]]
let end=0
for(let i=0;i<parts.length;i++){
let [id,t,d]=parts[i]
cmd.push('-threads','2','-ss',String(t),'-t',String(d+.15),'-i','/tmp/'+id+'-'+lang+'.mov','-i',lang+'/v'+(i+1)+'.png')
filters.push('['+i*2+':v]fps=30,scale=886:1926:flags=lanczos,crop=886:1920,setsar=1,trim=end_frame='+Math.round(d*30)+',setpts=PTS-STARTPTS[b'+i+']')
filters.push('[b'+i+']['+(i*2+1)+':v]overlay=x=0:y=\'64*pow(max(0,1-t/0.48),3)\':eval=frame:format=yuv420,format=yuv444p,settb=AVTB['+(i?'p':'s')+i+']')
if(i){end-=0.3;filters.push('[s'+(i-1)+'][p'+i+']xfade=transition=fade:duration=0.3:offset='+end.toFixed(2)+'[s'+i+']')}
end+=d
}
filters.push('[s5]drawbox=x=0:y=0:w=iw:h=111:color=0x062E28:t=fill,drawbox=x=0:y=107:w=iw:h=5:color=0x447667:t=fill[base]');filters.push('color=c=0xD9FF87:s=886x6:r=30:d=26.5[progress]');filters.push('[base][progress]overlay=x=-886+886*t/26.5:y=106[pbar]');cmd.push('-i',lang+'/banner.png');filters.push('[pbar][12:v]overlay=0:0,format=yuv420p[done]')
cmd.push('-f','lavfi','-i','anullsrc=r=48000:cl=stereo','-filter_complex',filters.join(';'),'-map','[done]','-map','13:a','-t',end.toFixed(2),'-c:a','aac','-b:a','256k','-c:v','libx264','-profile:v','high','-level:v','4.1','-pix_fmt','yuv420p','-threads','5','-preset','veryfast','-b:v','10500k','-x264-params','nal-hrd=cbr:force-cfr=1','-minrate','10500k','-maxrate','10500k','-bufsize','20M','-r','30','-movflags','+faststart',lang+'/final/00-OnTrail.mp4')
console.log(lang,end)
run('ffmpeg',cmd,{stdio:'inherit'})
