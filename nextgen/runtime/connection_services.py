"""Local message-queue configuration from Funcom's installed template."""
import hashlib
import ipaddress
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile


def ensure_tls(root, hostname, address):
    if not re.fullmatch(r"[a-z0-9-]+", hostname):
        raise ValueError("Invalid NextGen broker hostname.")
    address = str(ipaddress.IPv4Address(address))
    identity = f"2\n{hostname}\n{address}"
    root.mkdir(mode=0o700, parents=True, exist_ok=True)

    def run(*args):
        subprocess.run(["openssl", *args], check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=30)

    def existing(directory):
        return {"ca.pem": (root / "ca.pem").read_bytes(),
                **{name: (directory / name).read_bytes() for name in ("cert.pem", "key.pem")}}

    manifest = root / "identity"
    if manifest.is_file() and manifest.read_text() == identity:
        return existing(root)

    # Keep the installed CA and old leaf intact. A new Default Switch lease
    # needs a new leaf with the new IP, without replacing the private CA.
    if not (root / "ca.pem").exists() and not (root / "ca-key.pem").exists() and not manifest.exists():
        with tempfile.TemporaryDirectory(prefix=".ca-", dir=root) as staging:
            staging = Path(staging)
            run("req", "-x509", "-newkey", "rsa:3072", "-nodes", "-sha256", "-days", "3650",
                "-subj", "/CN=DST Local Connection CA", "-addext", "basicConstraints=critical,CA:TRUE",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                "-keyout", str(staging / "ca-key.pem"), "-out", str(staging / "ca.pem"))
            for name in ("ca-key.pem", "ca.pem"):
                (staging / name).chmod(0o600)
                (staging / name).replace(root / name)
    if not all((root / name).is_file() for name in ("ca.pem", "ca-key.pem")):
        raise ValueError("Connection certificate storage needs recovery.")

    leaves = root / "addresses"
    leaves.mkdir(mode=0o700, exist_ok=True)
    leaf = leaves / address
    if leaf.is_dir():
        if (leaf / "identity").read_text() != identity:
            raise ValueError("The saved NextGen broker certificate identity differs.")
        return existing(leaf)

    staging = Path(tempfile.mkdtemp(prefix=".leaf-", dir=leaves))
    try:
        run("req", "-new", "-newkey", "rsa:3072", "-nodes", "-sha256", "-subj", "/CN=" + hostname,
            "-keyout", str(staging / "key.pem"), "-out", str(staging / "request.pem"))
        names = ["DNS:" + hostname, "DNS:localhost", "IP:127.0.0.1", "IP:" + address]
        extension = staging / "extensions.cnf"
        extension.write_text("subjectAltName=" + ",".join(dict.fromkeys(names)) +
                             "\nextendedKeyUsage=serverAuth\nbasicConstraints=critical,CA:FALSE\n"
                             "keyUsage=critical,digitalSignature,keyEncipherment\n"
                             "authorityKeyIdentifier=keyid,issuer\nsubjectKeyIdentifier=hash\n")
        run("x509", "-req", "-in", str(staging / "request.pem"), "-CA", str(root / "ca.pem"),
            "-CAkey", str(root / "ca-key.pem"), "-set_serial", "0x" + secrets.token_hex(16),
            "-out", str(staging / "cert.pem"), "-days", "825", "-sha256", "-extfile", str(extension))
        run("verify", "-CAfile", str(root / "ca.pem"), "-verify_ip", address, str(staging / "cert.pem"))
        (staging / "identity").write_text(identity)
        for item in staging.iterdir():
            item.chmod(0o600)
        staging.rename(leaf)
    finally:
        if staging.is_dir():
            shutil.rmtree(staging)
    return existing(leaf)

def queue_spec(component,plan,template,tls):
    role={'rmq-admin':'admin','rmq-game':'game'}[component]
    stock=next(item['spec'] for item in template['world']['spec']['utilities']['messageQueues']['templates']
               if item['metadata']['name']==role)
    config=stock['configs']['system'].replace('$(RMQ_AUTH_BACKEND_1)','cache').replace(
        '$(RMQ_HTTP_AUTH_ADDRESS)',plan['names']['text-router']+':5059')
    if '$(' in config: raise ValueError('Unsupported message-queue template substitution.')
    plugins=stock['plugins']['system']
    known={'rabbitmq_management','rabbitmq_prometheus','rabbitmq_auth_backend_http','rabbitmq_auth_backend_cache'}
    if set(plugins)!=known: raise ValueError('Unsupported official message-queue plugin configuration.')
    files={
        'etc/rabbitmq/rabbitmq.conf':{'data':config},
        'etc/rabbitmq/enabled_plugins':{'data':'['+','.join(plugins)+'].\n'},
    }
    ports=[{'container':5672,'host':plan['ports'][component],'ip':'127.0.0.1' if role=='admin' else '0.0.0.0'}]
    if role=='game':
        ports.append({'container':15672,'host':plan['ports']['rmq-game-http'],'ip':'127.0.0.1'})
        for target,source in [('cacert.pem','ca.pem'),('cert.pem','cert.pem'),('key.pem','key.pem')]:
            files['etc/rabbitmq/'+target]={'data':tls[source],'uid':100,'gid':101,'mode':0o400}
    return {'environment':{'RABBITMQ_NODENAME':'rabbit@'+plan['names'][component],
                           'RABBITMQ_DEFAULT_USER':'dst-unused','RABBITMQ_DEFAULT_PASS':'disabled-by-http-auth'},
            'connectionCertificate': hashlib.sha256(tls['cert.pem']).hexdigest() if role == 'game' else None,
            'ports':ports,'files':files,
            'volumes':[{'name':plan['names'][component]+'-data','target':'/var/lib/rabbitmq'}],
            'health':{'Test':['CMD','rabbitmq-diagnostics','-q','ping'],'Interval':10_000_000_000,
                      'Timeout':5_000_000_000,'Retries':12,'StartPeriod':20_000_000_000}}
