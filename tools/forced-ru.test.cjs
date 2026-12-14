const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');
const exec = require('node:util').promisify(require('node:child_process').execFile);
test('TorrServer: select only Russian signs, download original SRT, reject HTML', {skip: process.platform !== 'win32'}, async t => {
  const hash='1'.repeat(40);
  const dir=fs.mkdtempSync(path.join(os.tmpdir(),'mpv-signs-test-'));
  const conf=path.join(dir,'server.conf');
  const data='1\r\n00:00:01,000 --> 00:00:03,000\r\nВход\r\n';
  const tracks=['ru|Надписи','ru|Full Signs','ru|Полные','en|Forced','ru|Signs & Songs','und|Forced','ru|Forced','ru|non-forced','und|RUS.Signs'];
  const server=http.createServer((req,res)=>{
    if(req.url==='/subs/'+hash+'/1') return res.end(JSON.stringify(tracks.map((entry,i)=>{
      const [lang,title]=entry.split('|');
      return {index:i+1,name:title+'.srt',title,lang,format:'srt'};
    })));
    if(req.url==='/subs/'+hash+'/1?track=1&format=original')return res.end(data);
    res.end('<html>error</html>');
  });
  await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>{server.close();fs.unlinkSync(conf);fs.rmdirSync(dir)});
  fs.writeFileSync(conf,'scheme=http\nhost=127.0.0.1\nport='+server.address().port);
  async function ask(action,track){
    const hex=Buffer.from(JSON.stringify({action,hash,video:1,track,format:'srt'})).toString('hex');
    const result=await exec('powershell.exe',['-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',path.resolve(__dirname,'../portable_config/maintenance/Find-Forced.ps1'),'-Settings',conf,'-RequestHex',hex],{windowsHide:true,timeout:12000});
    return JSON.parse(result.stdout);
  }
  assert.deepEqual((await ask('tracks')).items.map(x=>x.id),[1,5,7,9]);
  const file=(await ask('fetch',1)).items[0].file;
  try {assert.equal(fs.readFileSync(file,'utf8'),data)} finally {fs.unlinkSync(file)}
  assert.equal((await ask('fetch',5)).error,'invalid');
});
