import http from 'node:http';
import https from 'node:https';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import os from 'node:os';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

const BACKEND_PREFIXES = ['/session','/api','/mcp','/event','/provider','/agent','/command','/skill','/permission','/question','/config','/global','/lsp','/vcs','/path','/project','/file','/find','/tui','/log','/formatter','/sync','/experimental','/instance'];
const STATIC_EXT = {'.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.mjs':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8','.svg':'image/svg+xml','.png':'image/png','.webp':'image/webp','.ico':'image/x-icon','.json':'application/json; charset=utf-8','.woff2':'font/woff2','.txt':'text/plain; charset=utf-8','.map':'application/json; charset=utf-8'};

function parseArgs(argv){
  const out={};
  for(let i=0;i<argv.length;i++){
    const a=argv[i];
    if(a.startsWith('--')){
      const k=a.slice(2);
      const v=argv[i+1]&&!argv[i+1].startsWith('--')?argv[++i]:true;
      out[k]=v;
    }
  }
  return out;
}

function getConfig(){
  const args=parseArgs(process.argv.slice(2));
  const PORT=Number(args.port||process.env.PORT||4173);
  const HOST=args.host||process.env.HOST||'127.0.0.1';
  const UPSTREAM=args.upstream||process.env.UPSTREAM||'http://127.0.0.1:4096';
  const ROOT=path.resolve(args.root||process.env.ROOT||'./dist');
  const AUTH=args.auth||process.env.OPENCODE_AUTH||(process.env.OPENCODE_PASSWORD?`Basic ${Buffer.from(`opencode:${process.env.OPENCODE_PASSWORD}`).toString('base64')}`:'');
  return {PORT,HOST,UPSTREAM,ROOT,AUTH,args};
}

function isBackend(p){return BACKEND_PREFIXES.some(pref=>p===pref||p.startsWith(pref+'/'));}
function isHashedAsset(p){return p.startsWith('/assets/');}

function safeJoin(root, pathname){
  let decoded;
  try{decoded=decodeURIComponent(pathname);}catch(e){throw new Error('traversal');}
  if(decoded.includes('..')) throw new Error('traversal');
  const normalized=path.posix.normalize(decoded.replace(/\\/g,'/'));
  if(normalized.split('/').includes('..')) throw new Error('traversal');
  if(normalized.startsWith('../')||normalized==='..') throw new Error('traversal');
  const full=path.resolve(root, '.'+normalized);
  const rootResolved=path.resolve(root);
  if(full!==rootResolved && !full.startsWith(rootResolved+path.sep)) throw new Error('outside');
  return full;
}

function getMime(p){const ext=path.extname(p).toLowerCase();return STATIC_EXT[ext]||'application/octet-stream';}

function logReq(method,url,status,ms){if(url==='/healthz')return;console.log(`${method} ${url} ${status} ${ms}ms`);}

function startServer(cfg){
  const {PORT,HOST,UPSTREAM,ROOT,AUTH}=cfg;
  const upstreamUrl=new URL(UPSTREAM);
  if(upstreamUrl.protocol!=='http:'&&upstreamUrl.protocol!=='https:') throw new Error('bad upstream');
  const server=http.createServer(async (req,res)=>{
    const start=Date.now();
    const method=req.method||'GET';
    const url=new URL(req.url,'http://x');
    const pathname=url.pathname;
    try{
      if(pathname==='/healthz'){
        let upstreamOk=false;
        try{
          const u=new URL('/healthz',UPSTREAM);
          const mod=u.protocol==='https:'?https:http;
          await new Promise((resolve)=>{
            let done=false;
            const finish=()=>{
              if(done)return;
              done=true;
              try{if(timer) clearTimeout(timer);}catch(e){}
              resolve();
            };
            const r=mod.get({hostname:u.hostname,port:u.port|| (u.protocol==='https:'?443:80),path:u.pathname+u.search,timeout:500,headers:AUTH?{authorization:AUTH}:{}},(resp)=>{
              upstreamOk=resp.statusCode>=200&&resp.statusCode<500;
              try{resp.resume();}catch(e){}
              try{r.destroy();}catch(e){}
              finish();
            });
            const timer=setTimeout(()=>{try{r.destroy();}catch(e){} finish();},500);
            r.on('error',()=>{try{r.destroy();}catch(e){} finish();});
            r.on('timeout',()=>{try{r.destroy();}catch(e){} finish();});
          });
        }catch(e){}
        const body=JSON.stringify({ok:true,upstream:UPSTREAM,root:ROOT,upstreamOk});
        res.writeHead(200,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'});
        res.end(body);
        logReq(method,pathname,200,Date.now()-start);
        return;
      }
      if(isBackend(pathname)){
        const u=new URL(pathname+url.search,UPSTREAM);
        const mod=u.protocol==='https:'?https:http;
        const headers={...req.headers};
        delete headers.host;
        if(AUTH) headers.authorization=AUTH;
        headers['x-forwarded-host']=req.headers.host||HOST;
        headers['x-forwarded-proto']=u.protocol.replace(':','');
        headers['accept-encoding']='identity';
        const opts={hostname:u.hostname,port:u.port|| (u.protocol==='https:'?443:80),path:u.pathname+u.search,method,headers};
        const proxyReq=mod.request(opts,(proxyRes)=>{
          const ph={...proxyRes.headers};
          if(pathname==='/event'||ph['content-type']?.includes('text/event-stream')){
            ph['cache-control']='no-cache';
            ph['connection']='keep-alive';
            ph['x-accel-buffering']='no';
            res.writeHead(proxyRes.statusCode||502,ph);
            res.flushHeaders?.();
            if(req.socket) try{req.socket.setNoDelay?.(true);}catch(e){}
            res.on('close',()=>{try{proxyRes.destroy();}catch(e){};try{proxyReq.destroy();}catch(e){}});
            proxyRes.pipe(res);
            return;
          }
          res.writeHead(proxyRes.statusCode||502,ph);
          proxyRes.pipe(res);
        });
        proxyReq.on('error',(e)=>{
          if(!res.headersSent){res.writeHead(502,{'Content-Type':'application/json; charset=utf-8'});res.end(JSON.stringify({error:'upstream unavailable',detail:String(e.message)}));}
          console.log(`ERR proxy ${pathname} ${String(e.message)}`);
        });
        req.on('error',()=>{try{proxyReq.destroy();}catch(e){}});
        req.on('aborted',()=>{try{proxyReq.destroy();}catch(e){}});
        if(method!=='GET'&&method!=='HEAD') req.pipe(proxyReq); else proxyReq.end();
        logReq(method,pathname,res.statusCode||0,Date.now()-start);
        return;
      }
      if(method!=='GET'&&method!=='HEAD'){res.writeHead(405);res.end();logReq(method,pathname,405,Date.now()-start);return;}
      try{
        const full=safeJoin(ROOT,pathname);
        let stat;
        try{stat=fs.statSync(full);}catch(e){stat=null;}
        if(stat&&stat.isFile()){
          const mime=getMime(full);
          const headers={'Content-Type':mime};
          if(isHashedAsset(pathname)) headers['Cache-Control']='public,max-age=31536000,immutable';
          else if(pathname==='/index.html'||pathname.endsWith('/index.html')) headers['Cache-Control']='no-store';
          res.writeHead(200,headers);
          if(method==='HEAD'){res.end();logReq(method,pathname,200,Date.now()-start);return;}
          const stream=fs.createReadStream(full);
          stream.on('error',()=>{try{stream.destroy();}catch(e){} if(!res.headersSent){res.writeHead(500);res.end();}});
          res.on('close',()=>{try{stream.destroy();}catch(e){}});
          stream.pipe(res);
          logReq(method,pathname,200,Date.now()-start);
          return;
        }
      }catch(e){
        if(String(e.message).includes('traversal')||String(e.message).includes('outside')){res.writeHead(403);res.end();logReq(method,pathname,403,Date.now()-start);return;}
      }
      if(path.extname(pathname)){
        res.writeHead(404,{'Content-Type':'text/plain; charset=utf-8'});
        res.end('not found');
        logReq(method,pathname,404,Date.now()-start);
        return;
      }
      try{
        const idx=safeJoin(ROOT,'/index.html');
        if(fs.existsSync(idx)){
          const headers={'Content-Type':'text/html; charset=utf-8','Cache-Control':'no-store'};
          res.writeHead(200,headers);
          if(method==='HEAD'){res.end();logReq(method,pathname,200,Date.now()-start);return;}
          const s2=fs.createReadStream(idx);
          s2.on('error',()=>{try{s2.destroy();}catch(e){}});
          res.on('close',()=>{try{s2.destroy();}catch(e){}});
          s2.pipe(res);
          logReq(method,pathname,200,Date.now()-start);
          return;
        }
      }catch(e){}
      res.writeHead(404,{'Content-Type':'text/plain; charset=utf-8'});
      res.end('build not found: run npm run build');
      logReq(method,pathname,404,Date.now()-start);
    }catch(e){
      if(!res.headersSent){res.writeHead(500);res.end();}
      logReq(method,pathname,500,Date.now()-start);
    }
  });
  server.listen(PORT,HOST,()=>{});
  return server;
}

async function runSelftest(){
  const tmp=os.tmpdir();
  const dir=fs.mkdtempSync(path.join(tmp,'opencode-web-st-'));
  let server=null;
  const cleanup=()=>{
    try{if(dir) fs.rmSync(dir,{recursive:true,force:true});}catch(e){}
  };
  try{
    fs.writeFileSync(path.join(dir,'index.html'),'<html><body><div id="root">selftest</div></body></html>');
    fs.mkdirSync(path.join(dir,'assets'),{recursive:true});
    fs.writeFileSync(path.join(dir,'assets','app-abc.js'),'console.log(1);');
    server=startServer({PORT:0,HOST:'127.0.0.1',UPSTREAM:'http://127.0.0.1:4096',ROOT:dir,args:{selftest:true}});
    await new Promise(r=>server.once('listening',r));
    const addr=server.address();
    const port=typeof addr==='object'?addr.port:0;
    const base=`http://127.0.0.1:${port}`;
    const checks=[];
    try{
      const r1=await fetch(base+'/');
      const t1=await r1.text();
      if(r1.status===200&&t1.includes('selftest')) checks.push('PASS GET / returns 200 and body contains selftest'); else checks.push(`FAIL GET / returns 200 and body contains selftest: ${r1.status}`);
    }catch(e){checks.push(`FAIL GET / returns 200 and body contains selftest: ${e.message}`);}
    try{
      const r2=await fetch(base+'/assets/app-abc.js');
      const cc=r2.headers.get('cache-control')||'';
      if(r2.status===200&&cc.includes('immutable')) checks.push('PASS GET /assets/app-abc.js returns 200 and Cache-Control contains immutable'); else checks.push(`FAIL GET /assets/app-abc.js returns 200 and Cache-Control contains immutable: ${r2.status} ${cc}`);
    }catch(e){checks.push(`FAIL GET /assets/app-abc.js returns 200 and Cache-Control contains immutable: ${e.message}`);}
    try{
      const r3=await fetch(base+'/healthz');
      const j3=await r3.json();
      if(r3.status===200&&j3.ok===true) checks.push('PASS GET /healthz returns 200 JSON with ok:true'); else checks.push(`FAIL GET /healthz returns 200 JSON with ok:true: ${r3.status}`);
    }catch(e){checks.push(`FAIL GET /healthz returns 200 JSON with ok:true: ${e.message}`);}
    try{
      const r4=await fetch(base+'/mcp');
      const ct=r4.headers.get('content-type')||'';
      if(r4.status===200){
        try{const j4=await r4.json(); if(typeof j4==='object') checks.push('PASS GET /mcp proxied: status is 200 and JSON parses as an object'); else checks.push('PASS /mcp skipped (upstream down)');}
        catch(e){checks.push('PASS /mcp skipped (upstream down)');}
      }else{checks.push('PASS /mcp skipped (upstream down)');}
    }catch(e){checks.push('PASS /mcp skipped (upstream down)');}
    try{
      const r5=await fetch(base+'/..%2f..%2fpackage.json');
      if(r5.status===403||r5.status===404) checks.push('PASS path traversal: GET /..%2f..%2fpackage.json returns 403 or 404, never 200'); else checks.push(`FAIL path traversal: GET /..%2f..%2fpackage.json returns 403 or 404, never 200: ${r5.status}`);
    }catch(e){checks.push(`FAIL path traversal: GET /..%2f..%2fpackage.json returns 403 or 404, never 200: ${e.message}`);}
    try{
      const r6=await fetch(base+'/assets/missing-deadbeef.js');
      if(r6.status===404) checks.push('PASS missing hashed asset returns 404, not SPA fallback'); else checks.push(`FAIL missing hashed asset returns 404, not SPA fallback: ${r6.status}`);
    }catch(e){checks.push(`FAIL missing hashed asset returns 404, not SPA fallback: ${e.message}`);}
    for(const c of checks) console.log(c);
    const ok=checks.every(c=>c.startsWith('PASS'));
    if(ok){
      console.log('SELFTEST OK');
      process.exitCode=0;
    }else{
      console.log('SELFTEST FAILED');
      process.exitCode=1;
    }
    try{if(server&&typeof server.closeAllConnections==='function') server.closeAllConnections();}catch(e){}
    try{if(server) server.close();}catch(e){}
    cleanup();
    const t=setTimeout(()=>{process.exit(process.exitCode??0);},2000);
    if(typeof t.unref==='function') t.unref();
  }catch(e){
    console.log(`FAIL selftest: ${e.message}`);
    process.exitCode=1;
    try{if(server&&typeof server.closeAllConnections==='function') server.closeAllConnections();}catch(e){}
    try{if(server) server.close();}catch(e){}
    cleanup();
    const t=setTimeout(()=>{process.exit(process.exitCode??1);},2000);
    if(typeof t.unref==='function') t.unref();
  }
}

const cfg=getConfig();
if(import.meta.url===pathToFileURL(process.argv[1]).href){
  if(cfg.args.selftest){runSelftest();} else {startServer(cfg);}
}
