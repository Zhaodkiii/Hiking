// npm install esbuild@0.25.9 three@0.180.0
const fs=require('node:fs')
process.chdir(__dirname)
const build=require('esbuild').buildSync({entryPoints:['viewer.js'],bundle:true,minify:true,write:false,format:'esm',nodePaths:require.resolve.paths('three')})
const page=fs.readFileSync('viewer.html','utf8')
const license=fs.readFileSync(require.resolve('three').replace(/build\/three.cjs$/,'LICENSE'),'utf8')
fs.writeFileSync('../角色图鉴.html',page.replace('__DATA__',()=>fs.readFileSync('../UpCast.glb').toString('base64')).replace('__JS__',()=>build.outputFiles[0].text)+'<!--\n'+license+'\n-->')
