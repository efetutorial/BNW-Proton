#!/usr/bin/env python3
"""Public Minecraft downloads: verified upstream HTTPS, loopback HTTP for Proton."""
import hashlib, json, socket, threading, time, urllib.parse, urllib.request
from pathlib import Path
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
ROOT = Path(__file__).resolve().parent
CACHE = ROOT / 'download-cache'
CACHE.mkdir(exist_ok=True)
HOSTS = {'launcher.baso.network', 'piston-meta.mojang.com', 'piston-data.mojang.com', 'resources.download.minecraft.net', 'libraries.minecraft.net', 'meta.fabricmc.net', 'maven.fabricmc.net', 'maven.minecraftforge.net'}
BASE = 'http://127.0.0.1:18744/r/'
prepared, hashes, locks = {}, {}, {}
lock = threading.Lock()
slots = threading.BoundedSemaphore(16)
MUTABLE_URLS = {
    'https://launcher.baso.network/download/config-new.json',
    'https://launcher.baso.network/download/version_manifest_v2.json',
    'https://launcher.baso.network/download/all.json',
}
system_getaddrinfo = socket.getaddrinfo
dns_cache = {}
dns_lock = threading.Lock()

def download_getaddrinfo(host, port, family=0, type=0, proto=0, flags=0):
    if host not in HOSTS:
        return system_getaddrinfo(host, port, family, type, proto, flags)
    key = (host, port, type, proto, flags)
    with dns_lock:
        cached = dns_cache.get(key)
        if cached and time.monotonic() - cached[0] < 60:
            return cached[1]
        result = system_getaddrinfo(host, port, socket.AF_INET, type, proto, flags)
        dns_cache[key] = (time.monotonic(), result)
        return result

socket.getaddrinfo = download_getaddrinfo

def checked_url(url):
    p = urllib.parse.urlsplit(url)
    if p.scheme != 'https' or p.hostname not in HOSTS or p.username or p.password or p.port not in (None,443):
        raise ValueError('Unapproved download host')
    return p

def fetch(url, expected=None):
    checked_url(url)
    key = hashlib.sha256(url.encode()).hexdigest()
    path = CACHE / key
    with lock:
        gate = locks.setdefault(key, threading.Lock())
    with gate:
        expected = expected or hashes.get(url)
        if path.exists() and (url not in MUTABLE_URLS or time.time() - path.stat().st_mtime < 300):
            body = path.read_bytes()
            if not expected or hashlib.sha1(body).hexdigest() == expected:
                return body
            path.unlink()
        for attempt in range(3):
            try:
                with slots, urllib.request.urlopen(url, timeout=60) as response:
                    body = response.read()
                if expected and hashlib.sha1(body).hexdigest() != expected:
                    raise ValueError('Upstream SHA-1 mismatch: ' + urllib.parse.urlsplit(url).hostname)
                tmp = path.with_suffix('.part')
                tmp.write_bytes(body)
                tmp.replace(path)
                return body
            except Exception:
                if attempt == 2: raise
                time.sleep(1)

def local_url(url):
    p = checked_url(url)
    return BASE + p.netloc + p.path + ('?' + p.query if p.query else '')

def rewrite(value):
    if isinstance(value, dict):
        if isinstance(value.get('url'),str) and value.get('sha1'):
            hashes[value['url']] = value['sha1']
        return {k: rewrite(v) for k,v in value.items()}
    if isinstance(value,list):return [rewrite(v) for v in value]
    if isinstance(value,str) and value.startswith('https://'):
        p=urllib.parse.urlsplit(value)
        if p.hostname in HOSTS:return local_url(value)
    return value

def encode(value):return json.dumps(value,separators=(',',':'),ensure_ascii=False).encode()

def prepare():
    config_url='https://launcher.baso.network/download/config-new.json'
    prepared[config_url]=fetch(config_url)
    config=json.loads(prepared[config_url])
    game=config['game']['version']
    manifest_url='https://launcher.baso.network/download/version_manifest_v2.json'
    manifest=json.loads(fetch(manifest_url))
    entry=next(v for v in manifest['versions'] if v['id']==game)
    version_url=entry['url']
    version=json.loads(fetch(version_url,entry['sha1']))
    # Wine advertises AF_UNIX, but Java 21's UnixDomainSockets.localAddress
    # returns null here. The standard Windows selector uses a TCP wakeup pipe.
    compatibility_options=[
        '-Djava.nio.channels.spi.SelectorProvider=sun.nio.ch.WindowsSelectorProvider',
        '-Djdk.net.unixdomain.tmpdir=C:\\bnw-no-unix-sockets\\disabled',
        '-Djava.net.preferIPv4Stack=true',
    ]
    for option in compatibility_options:
        if option not in version['arguments']['jvm']:
            version['arguments']['jvm'].append(option)
    prepared[version_url]=encode(rewrite(version))
    entry=dict(entry,url=local_url(version_url),sha1=hashlib.sha1(prepared[version_url]).hexdigest())
    prepared[manifest_url]=encode(dict(manifest,versions=[entry]))
    all_url='https://launcher.baso.network/download/all.json'
    runtimes=json.loads(fetch(all_url))
    component=version['javaVersion']['component']
    chosen=runtimes['windows-x64'][component][0]
    runtime_url=chosen['manifest']['url']
    runtime=json.loads(fetch(runtime_url,chosen['manifest']['sha1']))
    prepared[runtime_url]=encode(rewrite(runtime))
    runtime_info=dict(chosen['manifest'],url=local_url(runtime_url),sha1=hashlib.sha1(prepared[runtime_url]).hexdigest(),size=len(prepared[runtime_url]))
    runtimes['windows-x64'][component]=[dict(chosen,manifest=runtime_info)]
    prepared[all_url]=encode(runtimes)
    print('Relay ready: Minecraft '+game+', '+component,flush=True)

class Handler(BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def do_GET(self):
        try:
            p=urllib.parse.urlsplit(self.path)
            if p.path == '/health':
                body=b'BNW download relay ready\n'
                self.send_response(200)
                self.send_header('Content-Length',str(len(body)))
                self.send_header('Connection','close')
                self.end_headers()
                self.wfile.write(body)
                self.close_connection=True
                return
            if p.path=='/version_manifest_v2.json':url='https://launcher.baso.network/download/version_manifest_v2.json'
            elif p.path=='/config-new.json':
                url='https://launcher.baso.network/download/config-new.json'
                config=json.loads(fetch(url))
                # Keep the publisher's signed update archive intact, but let
                # Proton download it through this HTTPS-verified local relay.
                for platform in config.get('platforms', {}).values():
                    update_url=platform.get('url')
                    if isinstance(update_url,str):
                        platform['url']=local_url(update_url)
                body=encode(config)
            elif p.path=='/all.json':url='https://launcher.baso.network/download/all.json'
            elif p.path.startswith('/fabric/v2/'):url='https://meta.fabricmc.net/v2/'+p.path[len('/fabric/v2/'):]
            elif p.path.startswith('/resources.minecraftxx/'):
                suffix=p.path[len('/resources.minecraftxx/'):]
                url='https://resources.download.minecraft.net/'+suffix
                hashes[url]=suffix.split('/')[-1]
            elif p.path.startswith('/r/'):
                url='https://'+p.path[len('/r/'):]+('?' + p.query if p.query else '')
            else:self.send_error(404);return
            checked_url(url)
            if p.path=='/config-new.json':
                pass
            else:
                body=prepared.get(url)
            if body is None:
                body=fetch(url)
                if url.startswith('https://meta.fabricmc.net/'):
                    body=encode(rewrite(json.loads(body)))
            self.send_response(200)
            self.send_header('Content-Type','application/octet-stream')
            self.send_header('Content-Length',str(len(body)))
            self.send_header('Connection','close')
            self.end_headers()
            self.wfile.write(body)
            self.close_connection=True
        except (BrokenPipeError,ConnectionResetError):pass
        except Exception as error:
            print('Relay failure: '+type(error).__name__+' '+str(error),flush=True)
            self.send_error(502,'Upstream download failed')
    def log_message(self,*args):pass

if __name__=='__main__':
    prepare()
    ThreadingHTTPServer(('127.0.0.1',18744),Handler).serve_forever()
