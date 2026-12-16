const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),http=require('node:http');
const exec=require('node:util').promisify(require('node:child_process').execFile);
test('S02E10 / absolute 34: sidecars, embedded MKV, wrong cuts and wrong episodes',{skip:process.platform!=='win32'},async t=>{
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'mpv-ready-'));
  const conf=path.join(dir,'server.conf'), hash='1'.repeat(40);
  const data='1\r\n00:00:01,000 --> 00:00:03,000\r\nВход\r\n';
  let name='Show - 34.mp4', side=true, bytes, subtitle=data;
  const server=http.createServer((req,res)=>{
    if(req.url==='/torrents'){
      let body='';req.on('data',d=>body+=d);
      return req.on('end',()=>{
        assert.deepEqual(JSON.parse(body),{action:'add',link:'magnet:?xt=urn:btih:'+hash,save:false});
        res.end(JSON.stringify({file_stats:[{id:1,path:name},{id:2,path:'Show.S02E11.mkv'},{id:3,path:'SP - 10.mkv'}]}));
      });
    }
    if(req.url.startsWith('/stream?'))return res.end(bytes);
    if(req.url==='/subs/'+hash+'/1') return res.end(JSON.stringify(side?[{index:5,title:'Show.EP34.rus.Signs.srt',name:'Signs',lang:'ru',format:'srt'}]:[]));
    if(req.url==='/subs/'+hash+'/1?track=5&format=original')return res.end(subtitle);
    res.writeHead(404).end();
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>{server.close();fs.rmSync(dir,{recursive:true,force:true})});
  fs.writeFileSync(conf,'scheme=http\nhost=127.0.0.1\nport='+server.address().port);
  let script=path.resolve(__dirname,'../portable_config/maintenance/Find-Forced.ps1');
  async function scan(duration=5){
    const hex=Buffer.from(JSON.stringify({action:'scan',hash,season:2,episode:10,absolute:34,duration})).toString('hex');
    const result=await exec('powershell.exe',['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',script,'-Settings',conf,'-RequestHex',hex],{windowsHide:true,timeout:15000});
    const parsed=JSON.parse(result.stdout);
    assert.ok(parsed.items,result.stdout);
    for(const item of parsed.items){
      try{assert.match(fs.readFileSync(item.file,'utf8'),/Вход/)}finally{fs.unlinkSync(item.file)}
    }
    return parsed.items;
  }
  assert.equal((await scan()).length,1);
  name='Show.S03E10.mp4';assert.equal((await scan()).length,0);
  name='Show.S02E10.mp4';subtitle=data.replace('03,000','30,000');assert.equal((await scan()).length,0);
  const ff=process.env.MPV_TEST_FFMPEG;
  if(!ff){t.diagnostic('Set MPV_TEST_FFMPEG for real embedded MKV');return}
  fs.mkdirSync(path.join(dir,'portable_config/maintenance'),{recursive:true});
  fs.copyFileSync(script,path.join(dir,'portable_config/maintenance/Find-Forced.ps1'));
  script=path.join(dir,'portable_config/maintenance/Find-Forced.ps1');
  fs.copyFileSync(ff,path.join(dir,'ffmpeg.exe'));
  fs.writeFileSync(path.join(dir,'test.srt'),data);
  await exec(ff,['-loglevel','error','-f','lavfi','-i','color=size=64x64:duration=5','-i','test.srt','-c:v','ffv1','-c:s','srt','-metadata:s:s:0','language=rus','-disposition:s:0','forced','video.mkv'],{cwd:dir,windowsHide:true});
  name='Show.EP34.mkv';bytes=fs.readFileSync(path.join(dir,'video.mkv'));side=false;
  const items=await scan();
  assert.equal(items.length,1);
  assert.equal(items[0].type,'MKV');assert.equal(items[0].verified,true);
  assert.equal((await scan(100)).length,0);
});
