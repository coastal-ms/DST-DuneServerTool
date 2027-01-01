"""Provision the isolated NextGen world using native Podman commands."""
import argparse
import base64
import hashlib
import ipaddress
import json
import math
import os
from datetime import datetime
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import time
import uuid
from urllib.request import ProxyHandler, build_opener

from connection_services import ensure_tls, queue_spec
import base_backup_guard
import director_settings
from core_services import DIRECTOR_CONFIG_PATH, game_spec, service_specs
import player_population
import local_loopback
from game_plan import plan_world
import map_memory
import map_demand
import regis_tanks
import sietches
from world_template import fresh_partition_sql, preserve_partition_ids, read_template, remap_partitions, validate_profile
from user_ini import configure_map

ROOT = Path(os.environ.get('DST_NEXTGEN_WORLD_ROOT', str(Path(__file__).resolve().parents[1])))
PRIVATE = ROOT / 'state'
ASSETS = ROOT / 'official'
SCRIPTS = Path(__file__).resolve().parent
OWNER = 'dst-nextgen-lab'
POSTGRES_PORT = 18935
MAPS = ('Overmap', 'Survival_1')
PARTITION_ASSIGNMENTS = '.dst-partition-assignments.json'
RESTORE_CATALOGUE = 'restore-partition-assignments.json'


def stock_template(assets=None):
    assets = ASSETS if assets is None else assets
    return read_template(assets / 'scripts/setup/templates/world-template.yaml')


def world_template(assets=None):
    assets = ASSETS if assets is None else assets
    template = stock_template(assets)
    mapping_path = assets / PARTITION_ASSIGNMENTS
    if mapping_path.is_file():
        mapping = json.loads(mapping_path.read_text(encoding='utf-8'))
        if mapping["templateSha256"] != template["sha256"]:
            raise ValueError("The saved partition assignments belong to a different server template.")
        return remap_partitions(template, {int(key): value for key, value in mapping["ids"].items()})

    path = PRIVATE / 'imported-partition-ids.json'
    assignments = json.loads(path.read_text(encoding='utf-8')) if path.exists() else {}
    return preserve_partition_ids(template, assignments)


def installed_template(assets=None):
    return sietches.bind(world_template(assets), sietches.settings(PRIVATE))


def lifecycle_partitions(template=None):
    catalogue = template if template is not None else installed_template()
    return {row['id']: row['map'] for row in catalogue['partitions'] if not row['blocked']}


def podman(*args, capture=False, data=None, check=True, timeout=None):
    result = subprocess.run(['podman', *map(str, args)], input=data, text=True,
                            stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, check=False, timeout=timeout)
    if check and result.returncode:
        raise RuntimeError(f'Podman {args[0]} failed (exit {result.returncode}).')
    return result


def save(path, value):
    tmp = path.with_suffix('.tmp')
    with tmp.open('w', encoding='utf-8') as file:
        file.write(value)
    tmp.chmod(0o600)
    tmp.replace(path)


def secret(name, initial):
    path = PRIVATE / name
    if not path.exists():
        save(path, initial())
    return path.read_text().strip()


def director_login_secret():
    # Like the world ID and broker credentials, this belongs to the private
    # world state, not a particular Director container or game build.
    value = secret("director-login.secret", lambda: base64.b64encode(secrets.token_bytes(64)).decode("ascii"))
    if len(base64.b64decode(value, validate=True)) != 64:
        raise ValueError("Invalid saved Director login configuration.")
    return value


def ready(name, test, attempts=60):
    for _ in range(attempts):
        if test():
            return
        time.sleep(2)
    raise RuntimeError(f'{name} did not become ready.')


def owned(kind, name):
    if podman(kind, 'exists', name, check=False).returncode == 0:
        result = json.loads(podman(kind, 'inspect', name, capture=True).stdout)[0]
        labels = result.get('labels') or result.get('Labels') or result.get('Config', {}).get('Labels') or {}
        if labels.get('io.dst.nextgen.owner') != OWNER:
            raise RuntimeError(f'{kind} {name} belongs to another installation.')
        return result


def container_states():
    listing = subprocess.run(["podman", "ps", "--all", "--filter", f"label=io.dst.nextgen.owner={OWNER}",
                              "--format", "{{.Names}}|{{.State}}|{{.StartedAt}}"],
                             capture_output=True, text=True, check=True, timeout=3).stdout
    states = {}
    for line in listing.splitlines():
        name, state, started = line.split("|")
        states[name] = (state, int(started))
    return states


def ensure(kind, name, *args):
    if not owned(kind, name):
        podman(kind, 'create', '--label', f'io.dst.nextgen.owner={OWNER}', *args, name)


def inventory(installation=None):
    import tarfile
    installation = ASSETS if installation is None else installation
    items = []
    for archive in (installation / 'images').glob('*/*.tar'):
        if archive.name not in {'server.tar', 'server-bg-director.tar', 'server-gateway.tar',
                                'server-text-router.tar', 'server-rabbitmq.tar',
                                'server-db-utils.tar', 'igw-postgres.tar'}:
            continue
        with tarfile.open(archive) as source:
            rows = json.load(source.extractfile('manifest.json'))
        tags = [tag for row in rows for tag in row['RepoTags']]
        if len(tags) != 1 or not re.fullmatch(
                r'registry\.funcom\.com/funcom/self-hosting/[a-z0-9-]+:[a-zA-Z0-9_.-]+', tags[0]):
            raise RuntimeError('Unexpected official image metadata.')
        items.append({'archive':archive.relative_to(installation / 'images').as_posix(), 'tags':tags})
    return {'images':items}


def image(assets, basename):
    return next(row['tags'][0] for row in assets['images'] if row['archive'].endswith('/' + basename))


def psql(database, sql, db='dune', user='dune', *, quiet=False, timeout=None):
    options = ('-q',) if quiet else ()
    return podman('exec', '-i', database, 'psql', '-X', *options, '-U', user, '-d', db,
                  '-v', 'ON_ERROR_STOP=1', '-A', '-t', capture=True, data=sql + '\n', timeout=timeout).stdout.strip()


def database_partitions(container, database):
    rows = psql(container, "SELECT partition_id::text || '|' || map || '|' || dimension_index "
                           "FROM dune.world_partition;", db=database, user="postgres").splitlines()
    return {(int(identifier), name, int(dimension))
            for identifier, name, dimension in (row.split("|") for row in rows)}


def database_oid(container, name):
    if not re.fullmatch(r"dune|dst_restore_[a-f0-9]{16}", name):
        raise ValueError("Invalid restore database name.")
    oid = psql(container, f"SELECT oid FROM pg_database WHERE datname='{name}';",
               db="postgres", user="postgres")
    return int(oid) if oid else None


def recover_restore_catalogue(container):
    journal = PRIVATE / RESTORE_CATALOGUE
    if not journal.is_file():
        return
    record = json.loads(journal.read_text(encoding="utf-8"))
    active = database_oid(container, "dune")
    if active == record["restoredOid"]:
        save(ASSETS / PARTITION_ASSIGNMENTS, json.dumps(record["mapping"], sort_keys=True))
    elif active is None or active != record["originalOid"]:
        raise ValueError("The active backup database and saved map assignments require recovery review.")
    journal.unlink()


def start(name):
    container = owned('container', name)
    if not container:
        raise RuntimeError(f'Container {name} has not been created.')
    if not container['State']['Running']:
        podman('start', name)


def component(name, image_ref, spec, network, replace_image=False):
    current = owned('container', name)
    if current:
        token_key = 'FuncomLiveServices__ServiceAuthToken'
        token = spec.get('environment', {}).get(token_key)
        current_env = current.get('Config', {}).get('Env') or []
        token_changed = token is not None and f'{token_key}={token}' not in current_env
        title = spec.get('environment', {}).get('BATTLEGROUP_TITLE')
        title_changed = title is not None and f'BATTLEGROUP_TITLE={title}' not in current_env
        address = spec.get('connectionAddress')
        address_changed = address is not None and '--RMQGameHostname='+address not in (current.get('Config', {}).get('Cmd') or [])
        advertised = spec.get('environment', {}).get('HOST_DATACENTER_IP_ADDRESS')
        address_changed = address_changed or (advertised is not None and
            f'HOST_DATACENTER_IP_ADDRESS={advertised}' not in current_env)
        datacenter = spec.get('environment', {}).get('HOST_DATACENTER_ID')
        address_changed = address_changed or (datacenter is not None and
            f'HOST_DATACENTER_ID={datacenter}' not in current_env)
        certificate = spec.get('connectionCertificate')
        installed_cert = PRIVATE / 'components' / name / 'etc/rabbitmq/cert.pem'
        certificate_changed = certificate is not None and (
            not installed_cert.is_file() or hashlib.sha256(installed_cert.read_bytes()).hexdigest() != certificate)
        director_env = spec.get('environment', {})
        scaling_changed = 'DST_DIRECTOR_SCALING' in director_env and any(
            f'{key}={director_env[key]}' not in current_env for key in ('DST_DIRECTOR_SCALING', 'KUBERNETES_SERVICE_HOST', 'KUBERNETES_SERVICE_PORT'))
        director_config_changed = False
        if DIRECTOR_CONFIG_PATH in spec.get('files', {}) and not current['State']['Running']:
            director_path = PRIVATE / 'components' / name / DIRECTOR_CONFIG_PATH
            desired_config = spec['files'][DIRECTOR_CONFIG_PATH]['data'].encode('utf-8')
            director_config_changed = not director_path.is_file() or director_path.read_bytes() != desired_config
            # A pre-upgrade Director has no login file mount. Recreate only
            # when stopped, even when the image and Director INI are unchanged.
            login = spec["files"].get("dst-director-login.secret")
            if login:
                folder = PRIVATE / "components" / name
                mounted = any(m.get("Destination") == "/dst-director-login.secret"
                              and m.get("Source") == str(folder / "dst-director-login.secret")
                              for m in current.get("Mounts") or [])
                director_config_changed |= not mounted or any(
                    not (folder / key).is_file() or (folder / key).read_bytes() != spec["files"][key]["data"].encode()
                    for key in ("dst-component.sh", "dst-director-login.secret"))
        if not replace_image or (current.get('ImageName') == image_ref and not any((token_changed, address_changed, certificate_changed, title_changed, scaling_changed, director_config_changed))):
            return
        if current['State']['Running']:
            raise ValueError("Stop the selected service before changing its runtime configuration.")
        previous = f"{name}-previous-{uuid.uuid4().hex[:12]}"
        podman("rename", name, previous)
        try:
            component(name, image_ref, spec, network)
        except (OSError, RuntimeError, ValueError):
            if owned('container', name):
                podman("rm", name)
            podman("rename", previous, name)
            raise
        podman("rm", previous, check=False)
        return
    files = PRIVATE / 'components' / name
    files.mkdir(parents=True, exist_ok=True)
    env = files / 'runtime.env'
    save(env, ''.join(f'{key}={value}\n' for key, value in spec.get('environment', {}).items()))
    argv = ['--name', name, '--label', f'io.dst.nextgen.owner={OWNER}',
            '--network', network, '--env-file', env, '--restart', 'no']
    volumes = spec.get('volumes', [])
    for volume in volumes:
        ensure('volume', volume['name'])
        argv.extend(['-v', volume['name'] + ':' + volume['target']])
    for port in spec.get('ports', []):
        argv.extend(['-p', f"{port['ip']}:{port['host']}:{port['container']}"])
    if spec.get('memory'):
        argv.extend(['--memory', str(spec['memory']), '--memory-swap', str(spec.get('memory_swap', spec['memory']))])
    for target, config in spec.get('files', {}).items():
        target = target if target.startswith('/') else '/' + target
        host = files / target.lstrip('/')
        if config.get('directory'):
            continue
        host.parent.mkdir(parents=True, exist_ok=True)
        contents = config['data']
        host.write_bytes(contents if isinstance(contents, bytes) else contents.encode())
        host.chmod(config.get('mode', 0o444))
        os.chown(host, config.get('uid', 0), config.get('gid', 0))
        access = 'rw' if config.get('writable') else 'ro'
        argv.extend(['-v', f'{host}:{target}:{access}'])
    for target, source in spec.get('compatibility_mounts', {}).items():
        argv.extend(['-v', f'{source}:{target}:ro'])
    if spec.get('entrypoint'):
        argv.extend(['--entrypoint', json.dumps(spec['entrypoint'])])
    podman('create', *argv, image_ref, *spec.get('command', []))


def start_map_container(name, current, image_ref, spec):
    previous = None
    notification_prefix = "-ini:engine:[ConsoleVariables]:server.NotificationSystem.Enabled="
    credential_prefix = "-ini:engine:[FuncomLiveServices]:ServerCommandsAuthToken="
    token_prefix = "-ini:engine:[FuncomLiveServices]:ServiceAuthToken="
    settings = tuple(arg for arg in spec["command"]
                     if arg.startswith((notification_prefix, credential_prefix, token_prefix, "-ExternalAddress=")))
    current_args = (current.get("Config", {}).get("Cmd") or []) if current else []
    launcher = PRIVATE / "components" / name / "dst-game.sh"
    launcher_changed = not launcher.is_file() or launcher.read_text() != spec["files"]["dst-game.sh"]["data"]
    environment = (current.get("Config", {}).get("Env") or []) if current else []
    running_name = next((entry.partition("=")[2] for entry in environment if entry.startswith("DST_SIETCH_NAME=")), "")
    name_changed = running_name != spec["environment"].get("DST_SIETCH_NAME", "")
    picker_flag = "DST_DIRECT_DEEP_DESERT=1"
    picker_changed = ((picker_flag in environment) != (spec["environment"].get("DST_DIRECT_DEEP_DESERT") == "1"))
    title = spec["environment"].get("BATTLEGROUP_TITLE")
    title_changed = title is not None and f"BATTLEGROUP_TITLE={title}" not in environment
    desired_mounts = {target: str(source) for target, source in spec.get("compatibility_mounts", {}).items()}
    current_mounts = {item["Destination"]: item["Source"] for item in current.get("Mounts", [])
                      if regis_tanks.is_mount(item["Destination"])} if current else {}
    if current and (current["HostConfig"]["Memory"] != spec["memory"]
                    or current["HostConfig"].get("MemorySwap", spec["memory"]) != spec.get("memory_swap", spec["memory"])
                    or current_args[:1] != spec['command'][:1]
                    or any(arg not in current_args for arg in settings)
                    or current_mounts != desired_mounts or launcher_changed or name_changed or picker_changed
                    or title_changed or current.get("ImageName") != image_ref):
        # Startup arguments require a replacement. Keep the map's Saved volume
        # and retain its previous container until the replacement starts.
        if current["State"]["Status"] not in {"exited", "stopped", "configured", "created"}:
            raise ValueError("Stop the map before applying a different startup configuration.")
        previous = f"{name}-previous-{uuid.uuid4().hex[:12]}"
        podman("rename", name, previous)
    try:
        component(name, image_ref, spec, 'host')
        start(name)
    except (OSError, RuntimeError, ValueError):
        if previous:
            replacement = owned("container", name)
            if replacement and replacement["State"]["Running"]:
                raise RuntimeError("The replacement map is running. Refresh its state before retrying.") from None
            if replacement:
                podman("rm", name)
            podman("rename", previous, name)
        raise
    else:
        if previous:
            podman("rm", previous, check=False)


def repair_startup_partitions(container, partitions):
    actual = {identifier: (name, dimension) for identifier, name, dimension in database_partitions(container, 'dune')}
    expected = {row['id']: (row['map'], row['dimension']) for row in partitions}
    missing = expected.keys() - actual.keys()
    unexpected = {actual[identifier] for identifier in actual.keys() - expected.keys()}
    if (any(actual[identifier] != expected[identifier] for identifier in actual.keys() & expected.keys())
            or any(expected[identifier] in unexpected for identifier in missing)):
        raise ValueError('Existing map partition assignments conflict with the installed world.')
    if missing:
        psql(container, fresh_partition_sql([row for row in partitions if row['id'] in missing], allow_existing=True),
             user='postgres')


def database(plan, assets, template, database_name='dune', *, repair_existing=False):
    if not re.fullmatch(r'dune|dst_fresh_[a-f0-9]{16}', database_name):
        raise ValueError('Invalid database initialization target.')
    network = plan['network']
    db = plan['databaseName']
    admin = secret('postgres-admin.password', lambda: secrets.token_urlsafe(38))
    app = secret('dune-app.password', lambda: secrets.token_urlsafe(38))
    ensure('network', network, '--driver', 'bridge')
    component(db, image(assets, 'igw-postgres.tar'),
              {'environment':{'POSTGRES_USER':'postgres','POSTGRES_DB':'postgres','POSTGRES_PASSWORD':admin},
               'volumes':[{'name':db,'target':'/var/lib/postgresql/data'}],
               'ports':[{'container':5432,'host':POSTGRES_PORT,'ip':'127.0.0.1'}]}, network)
    start(db)
    ready('PostgreSQL', lambda: podman('exec', db, 'pg_isready', '-U', 'postgres',
                                      '-d', 'postgres', check=False).returncode == 0)
    psql(db, "DO $$BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='dune') "
         "THEN CREATE ROLE dune LOGIN; END IF; END$$; ALTER ROLE dune LOGIN PASSWORD '" + app + "';",
         'postgres','postgres')
    if psql(db, f"SELECT 1 FROM pg_database WHERE datname='{database_name}';",'postgres','postgres') != '1':
        podman('exec', db, 'createdb', '-U', 'postgres', '-O', 'dune', database_name)
    if psql(db, "SELECT to_regclass('dune.world_partition') IS NOT NULL;", db=database_name) != 't':
        migrate_database(db, network, image(assets, 'server-db-utils.tar'), database_name)
    if psql(db, 'SELECT count(*) FROM dune.world_partition;', db=database_name) == '0':
        psql(db, fresh_partition_sql(template['partitions']), db=database_name)
    elif repair_existing:
        repair_startup_partitions(db, template['partitions'])
    maps = psql(db, "SELECT DISTINCT map FROM dune.world_partition WHERE map IN ('Overmap','Survival_1') ORDER BY map;",
                db=database_name)
    if maps.splitlines() != sorted(MAPS):
        raise RuntimeError('The new database does not match the required map partitions.')
    print('Fresh PostgreSQL schema and map partitions ready.', flush=True)


def migrate_database(container, network, image_ref, database_name):
    backups = PRIVATE / 'backups'
    backups.mkdir(exist_ok=True)
    podman('run', '--rm', '--pull=never', '--network', network,
           '-v', f'{PRIVATE}:/run/dst:ro',
           '-v', f'{backups}:/backups',
           '-v', f'{SCRIPTS / "migration-job.py"}:/tmp/nextgen-migrate.py:ro',
           '-e', f'DST_DATABASE_HOST={container}', '-e', f'DST_DATABASE_NAME={database_name}',
           '-e', f'DST_BACKUP_NAME=pre-migration-{int(time.time())}-{uuid.uuid4().hex[:8]}.dump',
           '--entrypoint', 'python3', image_ref, '/tmp/nextgen-migrate.py', timeout=240)


def private_guest_address(value):
    try:
        address = ipaddress.IPv4Address(value)
    except ipaddress.AddressValueError:
        return None
    if not any(
        address in network for network in (
            ipaddress.IPv4Network("10.0.0.0/8"),
            ipaddress.IPv4Network("172.16.0.0/12"),
            ipaddress.IPv4Network("192.168.0.0/16"),
        )
    ):
        return None
    return str(address)


def profile(addr):
    configured = private_guest_address(addr) if addr is not None else None
    if addr is not None and not configured:
        raise ValueError("NextGen requires a private isolated guest address.")
    routes = json.loads(subprocess.run(
        ["ip", "-j", "-4", "route", "show", "default"],
        capture_output=True, text=True, check=True, timeout=4,
    ).stdout)
    uplinks = {row["dev"] for row in routes if row.get("dev") and row.get("gateway")}
    interfaces = json.loads(subprocess.run(
        ["ip", "-j", "-4", "address", "show", "scope", "global", "up"],
        capture_output=True, text=True, check=True, timeout=4,
    ).stdout)
    assigned = {
        address for interface in interfaces if interface.get("ifname") in uplinks
        for entry in interface.get("addr_info", [])
        if entry.get("local") and (address := private_guest_address(entry["local"]))
    }
    if configured in assigned:
        address = configured
    elif len(assigned) == 1:
        address = assigned.pop()
    else:
        raise ValueError("The isolated NextGen guest address could not be uniquely verified.")
    installed = PRIVATE / 'setup-profile.json'
    saved = json.loads(installed.read_text(encoding='utf-8')) if installed.is_file() else {}
    return validate_profile({'name':saved.get('name','DST NextGen Lab'), 'region':saved.get('region','North America'),
                             'address':address, 'gamePortBase':7777, 'publicAddress':saved.get('publicAddress', ''),
                             'datacenterId':saved.get('datacenterId', 'dune-testing')})


def detect_public_address(profile):
    # Use the guest's Internet connection, including when Hyper-V runs on a
    # separate LAN host. Never use the Windows backend's saved WAN settings.
    opener = build_opener(ProxyHandler({}))
    for url in ("https://api.ipify.org", "https://checkip.amazonaws.com"):
        try:
            with opener.open(url, timeout=3) as response:
                address = response.read(64).decode("ascii").strip()
            public_address = validate_profile({**profile, "publicAddress": address}).get("publicAddress")
            if public_address:
                return public_address
        except (OSError, ValueError):
            continue
    raise ValueError("Could not detect the VM's public IPv4 address. Enter it manually.")


def connections(plan, template, tls):
    network = plan['network']
    for role in ('rmq-admin','rmq-game'):
        spec = queue_spec(role, plan, template, tls)
        component(plan['names'][role], plan['images'][role]['image'], spec, network, replace_image=True)
        start(plan['names'][role])
    for role in ('rmq-admin','rmq-game'):
        ready(role, lambda: podman('exec','--user','100:101',plan['names'][role],'rabbitmq-diagnostics','-q','ping',check=False).returncode == 0)
    print('Both RabbitMQ brokers ready.', flush=True)


def token_claims(token):
    try:
        parts = token.split('.')
        if len(parts) != 3 or len(token) > 16 * 1024 or any(not re.fullmatch(r'[A-Za-z0-9_-]+', part) for part in parts):
            raise ValueError()
        payload = parts[1]
        claims = json.loads(base64.urlsafe_b64decode(payload + '=' * (-len(payload) % 4)))
        if (not re.fullmatch(r'[a-fA-F0-9]+', claims['HostId'])
                or not re.fullmatch(r'[0-9]{1,5}', str(claims['TokenIndex']))
                or type(claims['exp']) is not int or claims['exp'] <= time.time()):
            raise ValueError()
    except (TypeError, KeyError, ValueError, UnicodeError):
        raise ValueError('Enter a valid, unexpired Funcom self-hosting token for this world.') from None
    return claims


def launch(plan, template, requested_partitions):
    token = (PRIVATE / 'funcom-lab-token').read_text().strip()
    claims = token_claims(token)
    configured = PRIVATE / 'setup-profile.json'
    selected_slot = json.loads(configured.read_text(encoding='utf-8'))['tokenIndex'] if configured.is_file() else 1
    if int(claims['TokenIndex']) != selected_slot:
        raise ValueError('The Funcom token slot differs from this NextGen world setup.')
    host_id = claims['HostId'].lower()
    credentials = {
        'token':token,
        'worldId':secret('world-id', lambda: 'sh-' + host_id + '-' + ''.join(secrets.choice('abcdefghijklmnopqrstuvwxyz') for _ in range(6))),
        'dbPassword': (PRIVATE / 'dune-app.password').read_text().strip(),
        'serverCommands':secret('server-commands.auth', lambda:secrets.token_urlsafe(36)),
        'apiKey':secret('gateway-api.key', lambda:str(uuid.uuid4())),
        'rmqSecret':secret('rmq-auth.secret',lambda:secrets.token_urlsafe(48)),
        'directorLogin':director_login_secret(),
        'tls':ensure_tls(PRIVATE / 'tls', plan['names']['rmq-game'],
                          plan['profile'].get('publicAddress', plan['profile']['address'])),
    }
    if not credentials['worldId'].startswith('sh-' + host_id + '-'):
        raise ValueError('The Funcom token belongs to a different NextGen world.')
    network = plan['network']
    connections(plan, template, credentials['tls'])
    bridge = owned('network', network)['subnets'][0]['gateway']
    if ipaddress.ip_address(bridge).version != 4:
        raise ValueError('The game bridge must have an IPv4 gateway.')
    director = owned('container', plan['names']['director'])
    # An existing world adopts the Director change on its next full start.
    legacy_director = director and director['State']['Running'] and 'DST_DIRECTOR_SCALING=1' not in (director['Config'].get('Env') or [])
    if not legacy_director:
        credentials['scaler'] = map_demand.prepare(sys.modules[__name__], plan['projectId'], bridge)
    director_source = director_settings.source_for_start(
        PRIVATE, director_settings.stock_settings(template), director_settings.read_saved(PRIVATE))
    specs = service_specs(plan, template, credentials, director_source=director_source)
    for role in ('text-router','director'):
        component(plan['names'][role], plan['images'][role]['image'], specs[role], network, replace_image=True)
        start(plan['names'][role])
    defaults = {name: (ASSETS/'scripts/setup/config'/name).read_text() for name in
                ('UserEngine.ini','UserGame.ini','UserServerCustomSettings.ini')}
    selections = sietches.settings(PRIVATE)
    for partition in requested_partitions:
        game = next(item for item in plan['games'] if item['partition'] == partition)
        name = game['map']
        container = 'dst-' + plan['projectId'] + '-game-' + str(partition)
        current = owned('container', container)
        if current and current['State']['Running']:
            continue
        map_defaults = configure_map(PRIVATE, container, defaults)
        spec = game_spec(plan, partition, credentials, bridge, map_defaults)
        spec['environment']['DST_SIETCH_NAME'] = sietches.name_for(selections, partition, name)
        if name == 'Overmap' and selections.get('disabledDeserts') and map_demand.restores_stock_deep_desert(template):
            spec['environment']['DST_DIRECT_DEEP_DESERT'] = '1'
        spec['volumes'] = [spec['volumes'][0]]
        spec['files']['home/dune/server/DuneSandbox/Saved/UserSettings'] = {'directory':True}
        for filename, data in map_defaults.items():
            spec['files']['home/dune/server/DuneSandbox/Saved/UserSettings/' + filename] = {'data':data, 'mode':0o600, 'uid':1000, 'gid':65534, 'writable':True}
        image_ref = plan['images']['game']['image']
        spec['compatibility_mounts'] = regis_tanks.mounts(PRIVATE, regis_tanks.game_build(image_ref), partition)
        start_map_container(container, current, image_ref, spec)
        print('Started ' + name, flush=True)
    component(plan['names']['gateway'], plan['images']['gateway']['image'], specs['gateway'], network, replace_image=True)
    start(plan['names']['gateway'])
    if any(partition == 1 for partition in requested_partitions):
        local_loopback.restore(PRIVATE, plan["profile"], {game["partition"] for game in plan["games"]})
    print('Gateway running. Check game readiness before joining.', flush=True)


def require_player_database(database):
    container = owned("container", database)
    if not container or not container["State"]["Running"]:
        raise ValueError("The battlegroup database is unavailable.")


def solari_currency(database):
    legacy = psql(database, "SELECT to_regprocedure('dune.get_solaris_id()') IS NOT NULL;") == "t"
    return "dune.get_solaris_id()" if legacy else "'Solaris'::dune.virtualwallettype"


def player_rows(database, query):
    require_player_database(database)
    result = psql(database, f"""
        BEGIN READ ONLY;
        SET LOCAL statement_timeout = '3s';
        {query}
        COMMIT;
    """, quiet=True)
    return json.loads(result) if result else None


def player_list(database):
    players = player_rows(database, """
        SELECT COALESCE(json_agg(row ORDER BY account_id), '[]'::json)
        FROM (
            SELECT COALESCE(ps.player_pawn_id, 0) AS id,
                   COALESCE(ps.account_id, 0) AS account_id,
                   COALESCE(ps.player_controller_id, 0) AS controller_id,
                   COALESCE(ps.character_name, '') AS name,
                   COALESCE(a.class, '') AS class,
                   COALESCE(a.map, '') AS map,
                   COALESCE(a.partition_id, 0) AS partition_id,
                   COALESCE(pf.faction_id, 0) AS faction_id,
                   COALESCE(f.name, '') AS faction_name,
                   COALESCE(ps.online_status::text, 'Offline') AS online_status
            FROM dune.player_state ps
            LEFT JOIN dune.actors a ON a.id = ps.player_pawn_id
            LEFT JOIN dune.player_faction pf ON pf.actor_id = ps.player_controller_id
            LEFT JOIN dune.factions f ON f.id = pf.faction_id
            ORDER BY account_id
            LIMIT 5000
        ) AS row;
    """)

    if not players:
        return players
    try:
        selections = sietches.settings(PRIVATE)
    except (OSError, ValueError):
        return players
    for player in players:
        map_name = {"HaggaBasin": "Survival_1", "DeepDesert": "DeepDesert_1"}.get(player["map"], player["map"])
        name = sietches.name_for(selections, player["partition_id"], map_name)
        if name:
            player["map_display_name"] = name
    return players


def player_roster(database):
    return player_rows(database, """
        SELECT COALESCE(json_agg(json_build_object(
            'player_id', player_id, 'name', name, 'map', map, 'status', status, 'last_seen', last_seen
        ) ORDER BY online_status DESC, last_avatar_activity DESC), '[]'::json)
        FROM (
            SELECT ps.player_controller_id AS player_id,
                   COALESCE(ps.character_name, '') AS name,
                   COALESCE(a.map, '') AS map,
                   ps.online_status::text AS status,
                   ps.online_status,
                   ps.last_avatar_activity,
                   COALESCE(to_char(ps.last_avatar_activity AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS'), '') AS last_seen
            FROM dune.player_state ps
            LEFT JOIN dune.actors a ON a.id = ps.player_controller_id
            ORDER BY ps.online_status DESC, ps.last_avatar_activity DESC
            LIMIT 5000
        ) AS row;
    """)


def player_detail(database, request):
    fields = {"pawn", "controller", "offset", "kind", "exceptions"}
    if not isinstance(request, dict) or request.keys() != fields:
        raise ValueError("Choose a character and an inventory page.")
    pawn, controller, offset = (request[name] for name in ("pawn", "controller", "offset"))
    kind, exceptions = request["kind"], request["exceptions"]
    if (type(pawn) is not int or not 0 < pawn < 2**63
            or type(controller) is not int or not 0 <= controller < 2**63
            or type(offset) is not int or not -1 <= offset < 2**31
            or kind not in ("item", "emote", "contract")
            or not isinstance(exceptions, list) or len(exceptions) > 5000
            or any(not isinstance(item, str) or len(item) > 256 for item in exceptions)):
        raise ValueError("Choose a valid character and inventory page.")
    inventory = """
        SELECT i.id, i.template_id, i.stack_size, COALESCE(i.quality_level, 0) AS quality_level,
               COALESCE(i.stats #>> '{FContractItemStats,1,ContractName,Name}', '') AS contract_name,
               inv.id AS inventory_id, inv.inventory_type,
               (inv.inventory_type = 33 AND EXISTS (
                   SELECT 1
                   FROM dune.actor_inventories ai
                   WHERE ai.inventory_id = inv.id
                     AND ai.component_name_hash = -689927216
               )) AS is_reserve,
               COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'CurrentDurability'), 'N/A') AS durability,
               COALESCE((i.stats->'FItemStackAndDurabilityStats'->1->>'MaxDurability'), 'N/A')     AS max_durability,
               COALESCE((i.stats->'FFillableItemStats'->1->>'CurrentAmount'), 'N/A')               AS water_amount,
               COALESCE((i.stats->'FFillableItemStats'->1->>'FillableType'), '')                   AS water_type,
               i.stats->'FFillableItemStats'->1->>'MaxAmount' AS water_capacity,
               CASE
                   WHEN jsonb_typeof(i.stats->'FWeaponItemStats') = 'array'
                    AND jsonb_typeof(i.stats->'FWeaponItemStats'->1) = 'object'
                       THEN COALESCE(i.stats->'FWeaponItemStats'->1->>'CurrentAmmo', '0')
                   ELSE 'N/A'
               END                                                                                AS current_ammo,
               NOT (i.stats ? 'FWeaponItemStats') AS weapon_stats_missing,
               NOT (i.stats ? 'FFillableItemStats') AS water_stats_missing
        FROM dune.items i
        JOIN dune.inventories inv ON i.inventory_id = inv.id
        WHERE inv.actor_id = REQUEST_PAWN::bigint
          AND inv.inventory_type IS DISTINCT FROM 30
    """.replace("REQUEST_PAWN", str(pawn))
    if offset >= 0:
        # Bind the catalog exceptions as JSON data. Base64 keeps the generated SQL
        # literal independent from characters inside template IDs.
        encoded = base64.b64encode(json.dumps(exceptions).encode("utf-8")).decode("ascii")
        known = ("lower(i.template_id) IN (SELECT jsonb_array_elements_text("
                 f"convert_from(decode('{encoded}', 'base64'), 'UTF8')::jsonb))")
        emote = "i.template_id ~* 'Emote'"
        contract = "i.template_id ~* '^(D_)?Contract'"
        matches = {
            "item": f"((NOT ({emote}) AND NOT ({contract})) OR {known})",
            "emote": f"({emote} AND NOT ({known}))",
            "contract": f"({contract} AND NOT ({emote}) AND NOT ({known}))",
        }
        inventory += f" AND {matches[kind]} ORDER BY i.template_id, i.id LIMIT 29 OFFSET {offset}"
    else:
        inventory += " ORDER BY i.template_id, i.id LIMIT 5000"
    specs = """
        SELECT track_type::text AS track_type, xp_amount, level
        FROM dune.specialization_tracks
        WHERE player_id = REQUEST_CONTROLLER::bigint
        ORDER BY track_type
    """.replace("REQUEST_CONTROLLER", str(controller))
    currency = """
        SELECT currency_id, balance
        FROM dune.player_virtual_currency_balances
        WHERE player_controller_id = REQUEST_CONTROLLER::bigint
        ORDER BY currency_id
    """.replace("REQUEST_CONTROLLER", str(controller))
    result = player_rows(database, f"""
        SELECT json_build_object(
          'inventory', COALESCE((SELECT json_agg(item) FROM ({inventory}) item), '[]'::json),
          'specs', COALESCE((SELECT json_agg(track) FROM ({specs} LIMIT 500) track), '[]'::json),
          'currency', COALESCE((SELECT json_agg(balance) FROM ({currency} LIMIT 500) balance), '[]'::json)
        )
        WHERE EXISTS (SELECT 1 FROM dune.player_state WHERE player_pawn_id = {pawn}
                      AND ({controller} = 0 OR player_controller_id = {controller}));
    """)
    if not result:
        raise ValueError("The character was not found in this NextGen world.")
    return result


def rename_player(database, request):
    if not isinstance(request, dict) or request.keys() != {"accountId", "name"}:
        raise ValueError("Choose a character and enter a name.")
    account, name = request["accountId"], request["name"]
    if (type(account) is not int or not 0 < account < 2**63 or not isinstance(name, str)
            or not name.strip() or "\0" in name or len(name.encode("utf-8")) > 256):
        raise ValueError("Choose a valid character name.")
    require_player_database(database)
    encoded = base64.b64encode(name.encode("utf-8")).decode("ascii")
    result = psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '3s';
        SELECT dune.set_character_name({account}::bigint, convert_from(decode('{encoded}', 'base64'), 'UTF8'))
        WHERE EXISTS (SELECT 1 FROM dune.player_state WHERE account_id = {account});
        SELECT EXISTS (SELECT 1 FROM dune.player_state WHERE account_id = {account}
                       AND character_name = convert_from(decode('{encoded}', 'base64'), 'UTF8'));
        COMMIT;
    """, quiet=True)
    if result.splitlines()[-1:] != ["t"]:
        raise ValueError("The character name change was not confirmed by this world.")


def adjust_wallet(database, request, scrip=False):
    fields = {"controllerId", "amount", "currencyId"} if scrip else {"controllerId", "amount"}
    if not isinstance(request, dict) or request.keys() != fields:
        raise ValueError("Choose a character and enter a wallet adjustment.")
    controller, amount = request["controllerId"], request["amount"]
    if type(controller) is not int or not 0 < controller < 2**63 or type(amount) is not int or not -2**63 <= amount < 2**63:
        raise ValueError("Choose a valid character and wallet amount.")
    require_player_database(database)
    currency = solari_currency(database)
    currency_id = None
    if scrip:
        currency_id = request["currencyId"]
        if type(currency_id) is not int or not 0 <= currency_id <= 32767:
            raise ValueError("Choose a valid scrip currency ID.")
        if currency == "dune.get_solaris_id()":
            if not currency_id:
                detected = player_rows(database, """
                    SELECT to_json(CASE WHEN count(DISTINCT currency_id) > 1 THEN NULL
                                        ELSE COALESCE(min(currency_id), 1) END)
                    FROM dune.player_virtual_currency_balances WHERE currency_id <> dune.get_solaris_id();
                """)
                if detected is None:
                    raise ValueError("More than one scrip currency exists. Supply its currency ID.")
                currency_id = detected
            if str(currency_id) == psql(database, "SELECT dune.get_solaris_id();"):
                raise ValueError("Choose a scrip currency ID.")
            currency = f"{currency_id}::smallint"
        else:
            currency_id = "HouseCredit"
            currency = "'HouseCredit'::dune.virtualwallettype"
    result = psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '3s';
        SELECT dune.adjust_player_virtual_currency_balance({controller}::bigint, {currency}, {amount}::bigint)
        WHERE EXISTS (SELECT 1 FROM dune.player_state WHERE player_controller_id = {controller});
        COMMIT;
    """, quiet=True)
    if not result:
        raise ValueError("The character wallet was not found in this NextGen world.")
    return {"new_balance": int(result), "currency_id": currency_id}


def player_stats(database, request):
    pawn = request.get("pawn") if isinstance(request, dict) and request.keys() == {"pawn"} else None
    if type(pawn) is not int or not 0 < pawn < 2**63:
        raise ValueError("Choose a valid character.")
    require_player_database(database)
    solari = solari_currency(database)
    scrip = "'HouseCredit'::dune.virtualwallettype"
    if solari == "dune.get_solaris_id()":
        scrip = "(SELECT CASE WHEN count(*) > 1 THEN NULL ELSE coalesce(min(id), 1) END FROM other_wallets)"
    scrip_balance = f"""CASE WHEN {scrip} IS NULL THEN NULL ELSE COALESCE((SELECT balance FROM balances
                      WHERE currency_id={scrip}), 0) END"""
    return player_rows(database, f"""
        WITH player AS (SELECT * FROM dune.player_state WHERE player_pawn_id = {pawn}),
        balances AS (
            SELECT currency_id, balance FROM dune.player_virtual_currency_balances
            WHERE player_controller_id = (SELECT player_controller_id FROM player)
        ), other_wallets AS (
            SELECT DISTINCT currency_id AS id FROM dune.player_virtual_currency_balances WHERE currency_id <> {solari}
        )
        SELECT to_jsonb(stats) FROM (
            SELECT ps.player_pawn_id AS pawn_id,
                   COALESCE(ps.account_id, 0) AS account_id,
                   COALESCE(ps.player_controller_id, 0) AS controller_id,
                   COALESCE(ps.character_name, '') AS character_name,
                   COALESCE(a.class, '') AS class,
                   COALESCE(a.map, '') AS map,
                   COALESCE(ps.online_status::text, 'Offline') AS online_status,
                   COALESCE(to_char(ps.last_avatar_activity AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), '') AS last_seen,
                   COALESCE(pf.faction_id, 0) AS faction_id,
                   COALESCE(f.name, '') AS faction_name,
                   COALESCE((SELECT balance FROM balances WHERE currency_id = {solari}), 0) AS solaris,
                   COALESCE((SELECT sum(balance) FROM balances), 0) AS total_currency,
                   {scrip_balance} AS scrip,
                   COALESCE((a.properties->'TechKnowledgePlayerComponent'->>'m_TechKnowledgePoints')::int, 0) AS intel,
                   COALESCE((SELECT json_agg(json_build_object('faction_id', rep.faction_id, 'faction_name', rf.name,
                            'reputation', COALESCE(rep.reputation_amount, 0)) ORDER BY rep.faction_id)
                             FROM dune.player_faction_reputation rep JOIN dune.factions rf ON rf.id=rep.faction_id
                             WHERE rep.actor_id=ps.player_controller_id), '[]'::json) AS faction_reps
            FROM player ps
            LEFT JOIN dune.actors a ON a.id=ps.player_pawn_id
            LEFT JOIN dune.player_faction pf ON pf.actor_id=ps.player_controller_id
            LEFT JOIN dune.factions f ON f.id=pf.faction_id
        ) stats;
    """)


def player_specs(database, request):
    if not isinstance(request, dict) or request.keys() != {"pawn", "controller"}:
        raise ValueError("Choose a character.")
    pawn, controller = request["pawn"], request["controller"]
    if type(pawn) is not int or not 0 < pawn < 2**63 or type(controller) is not int or not 0 < controller < 2**63:
        raise ValueError("Choose a valid character.")
    return player_rows(database, f"""
        SELECT json_build_object(
          'tracks', COALESCE((SELECT json_agg(json_build_object('track_type', track_type, 'xp', xp_amount, 'level', level)
                                            ORDER BY track_type)
                              FROM dune.specialization_tracks WHERE player_id = {controller}), '[]'::json),
          'keystones_total', (SELECT count(*) FROM dune.purchased_specialization_keystones WHERE player_id = {controller})
        )
        WHERE EXISTS (SELECT 1 FROM dune.player_state WHERE player_pawn_id = {pawn} AND player_controller_id = {controller});
    """)


def set_spec_level(database, request):
    if not isinstance(request, dict) or request.keys() != {"controllerId", "track", "level", "xp"}:
        raise ValueError("Choose a character, specialization, and level.")
    controller, track, level, xp = (request[key] for key in ("controllerId", "track", "level", "xp"))
    if (type(controller) is not int or not 0 < controller < 2**63 or not isinstance(track, str)
            or not re.fullmatch(r"[A-Za-z0-9_]{1,64}", track)
            or type(level) is not int or not 0 <= level <= 100 or type(xp) is not int or not 0 <= xp <= 2**31-1):
        raise ValueError("Choose a valid character, specialization, and level.")
    require_player_database(database)
    result = psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '3s';
        SELECT dune.set_specialization_xp_and_level({controller}::bigint, '{track}'::dune.specializationtracktype,
                                                   {xp}::integer, {level}::real)
        WHERE EXISTS (SELECT 1 FROM dune.player_state WHERE player_controller_id = {controller});
        SELECT EXISTS (SELECT 1 FROM dune.specialization_tracks WHERE player_id = {controller}
                       AND track_type::text = '{track}' AND level = {level});
        COMMIT;
    """, quiet=True)
    if result.splitlines()[-1:] != ["t"]:
        raise ValueError("The specialization change was not confirmed by this world.")


DURABILITY_BLOCK = 'FItemStackAndDurabilityStats'


def repair_item_filter(request):
    if not isinstance(request, dict) or request.keys() not in ({"itemId"}, {"pawn", "inventoryTypes"}):
        raise ValueError("Select an item or character to repair.")
    if "itemId" in request:
        item_id = request["itemId"]
        if type(item_id) is not int or not 0 < item_id < 2**63:
            raise ValueError("Choose a valid item ID.")
        return f"i.id = {item_id}", None
    pawn, types = request["pawn"], request["inventoryTypes"]
    if (type(pawn) is not int or not 0 < pawn < 2**63 or not isinstance(types, list) or not 1 <= len(types) <= 64
            or any(type(value) is not int or not 0 <= value < 2**31 for value in types)):
        raise ValueError("Choose a valid character and inventory selection.")
    inventory_types = ",".join(map(str, types))
    return (f"EXISTS (SELECT 1 FROM dune.inventories inv WHERE inv.id = i.inventory_id "
            f"AND inv.actor_id = {pawn} AND inv.inventory_type IN ({inventory_types}))"), pawn


def repair_info(database, request):
    condition, pawn = repair_item_filter(request)
    offline = (f"EXISTS (SELECT 1 FROM dune.player_state WHERE player_pawn_id = {pawn} AND online_status::text = 'Offline')"
               if pawn else "true")
    result = player_rows(database, f"""
        SELECT json_build_object('items', COALESCE((SELECT json_agg(row) FROM (
            SELECT i.id, i.template_id,
                   (i.stats #>> '{{{DURABILITY_BLOCK},1,MaxDurability}}')::float8 AS max,
                   (i.stats #>> '{{{DURABILITY_BLOCK},1,CurrentDurability}}')::float8 AS current,
                   (i.stats #>> '{{{DURABILITY_BLOCK},1,DecayedMaxDurability}}')::float8 AS decayed
            FROM dune.items i WHERE {condition} AND jsonb_typeof(i.stats->'{DURABILITY_BLOCK}'->1) = 'object'
            ORDER BY i.id LIMIT 5000
        ) row), '[]'::json))
        WHERE {offline};
    """)
    if result is None:
        raise ValueError("Verify that the character is offline before repairing their gear.")
    return result


def repair_items(database, request):
    if not isinstance(request, dict) or set(request) != {"selection", "items"}:
        raise ValueError("Review the selected items before repairing them.")
    condition, pawn = repair_item_filter(request["selection"])
    rows = request["items"]
    if (not isinstance(rows, list) or not 1 <= len(rows) <= (5000 if pawn else 1)
            or any(not isinstance(row, dict) or row.keys() != {"id", "template", "durability"}
                   or type(row["id"]) is not int or not 0 < row["id"] < 2**63
                   or not isinstance(row["template"], str) or not 1 <= len(row["template"]) <= 256
                   or type(row["durability"]) not in (int, float) or not math.isfinite(row["durability"])
                   or row["durability"] <= 0 for row in rows)
            or len({row["id"] for row in rows}) != len(rows)):
        raise ValueError("Review valid durability values for the selected items.")
    require_player_database(database)
    offline = (f"EXISTS (SELECT 1 FROM dune.player_state WHERE player_pawn_id = {pawn} AND online_status::text = 'Offline' FOR UPDATE)"
               if pawn else "true")
    data = base64.b64encode(json.dumps(rows).encode("utf-8")).decode("ascii")
    result = psql(database, f"""
        BEGIN;
        SET LOCAL statement_timeout = '10s';
        WITH requested AS (
            SELECT * FROM jsonb_to_recordset(convert_from(decode('{data}', 'base64'), 'UTF8')::jsonb)
            AS r(id bigint, template text, durability float8)
        ), targets AS (
            SELECT i.id, greatest(r.durability,
                         (i.stats #>> '{{{DURABILITY_BLOCK},1,MaxDurability}}')::float8,
                         (i.stats #>> '{{{DURABILITY_BLOCK},1,CurrentDurability}}')::float8,
                         (i.stats #>> '{{{DURABILITY_BLOCK},1,DecayedMaxDurability}}')::float8) AS durability
            FROM dune.items i JOIN requested r ON i.id=r.id AND i.template_id=r.template
            WHERE {condition} AND {offline} AND jsonb_typeof(i.stats->'{DURABILITY_BLOCK}'->1) = 'object'
            ORDER BY i.id FOR UPDATE OF i
        ), updated AS (
            UPDATE dune.items i SET stats=jsonb_set(jsonb_set(jsonb_set(i.stats,
                '{{{DURABILITY_BLOCK},1,MaxDurability}}', to_jsonb(t.durability), true),
                '{{{DURABILITY_BLOCK},1,CurrentDurability}}', to_jsonb(t.durability), true),
                '{{{DURABILITY_BLOCK},1,DecayedMaxDurability}}', to_jsonb(t.durability), true)
            FROM targets t WHERE i.id=t.id AND (SELECT count(*) FROM targets) = {len(rows)}
            RETURNING t.durability
        ) SELECT json_build_object('repaired', count(*), 'durability', max(durability)) FROM updated;
        COMMIT;
    """, quiet=True)
    receipt = json.loads(result)
    if receipt["repaired"] != len(rows):
        raise ValueError("The character or selected inventory changed. Refresh before repairing gear.")
    return receipt


def recent_heartbeats(director):
    heartbeats = {}
    try:
        observed = subprocess.run(['podman','logs','--since','35s','--tail','3000',director],
                                  text=True, errors='replace', stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, check=False, timeout=2)
    except subprocess.TimeoutExpired:
        return heartbeats
    if observed.returncode == 0:
        now = time.time()
        for line in observed.stdout.splitlines():
            _, marker, message = line.partition('Received server state: ')
            if not marker:
                continue
            try:
                state = json.loads(message)
                partition, stamp = state['partitionId'], state['reportTimestamp']
                if type(partition) is not int or type(stamp) not in {int,float} or not now-35 <= stamp <= now+5:
                    continue
                if type(state.get('ready')) is not bool or not isinstance(state.get('players'), list):
                    continue
                if stamp >= heartbeats.get(partition, {}).get('observedAt', 0):
                    heartbeats[partition] = {'gameReady': state['ready'], 'playerEntries': state['players'], 'observedAt': stamp}
            except (ValueError, KeyError, TypeError):
                continue
    return heartbeats


def world_status(plan, partitions):
    director = plan['names']['director']
    heartbeats = recent_heartbeats(director) if owned('container', director) else {}
    database = plan['databaseName']
    containers = {
        partition: owned('container', 'dst-' + plan['projectId'] + '-game-' + str(partition))
        for partition in partitions
    }
    running_since = {
        partition: datetime.fromisoformat(container['State']['StartedAt']).timestamp()
        for partition, container in containers.items() if container and container['State']['Running']
    }
    arrivals = player_population.confirmed_arrivals(heartbeats, running_since, time.time())
    population = player_population.read(lambda sql: psql(database, sql, quiet=True, timeout=2.5), partitions, arrivals)

    maps = []
    for game in plan['games']:
        if game['partition'] not in partitions:
            continue
        partition = game['partition']
        container = containers[partition]
        row = {'map':game['map'],'partition':partition,'state':'not-created','gameReady':None}
        if container:
            status = container['State']
            row['state'] = status['Status']
            heartbeat = heartbeats.get(partition)
            if status['Running']:
                if heartbeat and heartbeat['observedAt'] < running_since[partition]:
                    heartbeat = None
                row.update(player_population.for_map(partition, heartbeat, population))
        maps.append(row)
    gateway = owned('container', plan['names']['gateway'])
    print(json.dumps({'name':plan['profile']['name'], 'backend':'podman',
                      'worldId':(PRIVATE / 'world-id').read_text().strip(), 'maps':maps,
                      'gatewayRunning':bool(gateway and gateway['State']['Running'])}))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('phase', choices=['database','connections','start','status'])
    parser.add_argument('--address', required=True)
    parser.add_argument('--partition', type=int)
    parser.add_argument('--fresh-database')
    args = parser.parse_args()
    if args.fresh_database is not None and (args.phase != 'database' or not re.fullmatch(r'dst_fresh_[a-f0-9]{16}', args.fresh_database)):
        parser.error('--fresh-database requires database mode and a generated target name.')
    if args.partition is not None and args.phase != 'start':
        parser.error('--partition is only valid for start.')
    if socket.gethostname() != OWNER or os.geteuid() != 0:
        raise SystemExit('Run the world setup as administrator inside the isolated NextGen guest.')
    os.umask(0o077)
    if args.phase == 'status':
        project = (PRIVATE / 'project-id').read_text().strip()
    else:
        PRIVATE.mkdir(exist_ok=True)
        project = secret('project-id', lambda:uuid.uuid4().hex)
    if args.phase != 'status' and (PRIVATE / RESTORE_CATALOGUE).is_file():
        restore_database = 'dst-' + project + '-postgres'
        start(restore_database)
        ready('PostgreSQL', lambda: podman(
            'exec', restore_database, 'pg_isready', '-U', 'postgres', check=False).returncode == 0, attempts=15)
        recover_restore_catalogue(restore_database)
    template = installed_template()
    partitions = lifecycle_partitions(template)
    if args.partition is not None and args.partition not in partitions:
        parser.error('The requested partition is not installed.')
    assets = inventory()
    prefix = 'dst-' + project
    memory_policy = map_memory.policy(PRIVATE)
    swap_policy = {"enabled": True, "perServerGiB": map_memory.SWAP_PER_MAP // map_memory.GIB} if memory_policy["swap"] else None
    plan = plan_world(project, profile(args.address), template, assets,
                      {'name':prefix+'-postgres','network':prefix+'-network','port':POSTGRES_PORT},
                      memory_overrides=map_memory.overrides(PRIVATE, template, partitions.values()), swap_policy=swap_policy)
    if args.phase == 'status':
        world_status(plan, partitions)
        return
    if args.phase == 'start':
        gateway = owned('container', plan['names']['gateway'])
        if gateway and gateway['State']['Running'] and ('--RMQGameHostname=' + plan['profile'].get('publicAddress', plan['profile']['address'])
                not in (gateway.get('Config', {}).get('Cmd') or [])):
            raise ValueError('The NextGen VM address changed. Restart the selected battlegroup to refresh its connection address.')
        requested = (args.partition,) if args.partition is not None else tuple(
            partition for partition, name in partitions.items() if name in MAPS)
        limits = {row['map']:row['memoryBytes'] for row in plan['maps']}
        pending = []
        for partition in requested:
            name = partitions[partition]
            current = owned('container', 'dst-' + project + '-game-' + str(partition))
            if not current or not current['State']['Running']:
                pending.append(name)
        available = map_memory.host_memory()["MemAvailable"]
        if pending and available < sum(map_memory.admission_bytes(limits[name], memory_policy["shared"]) for name in pending) + map_memory.RESERVE:
            raise RuntimeError('Insufficient guest memory for the requested maps and 2 GiB of headroom.')
        if pending and memory_policy["swap"]:
            try:
                map_memory.ensure_swap(PRIVATE)
            except ValueError as error:
                raise RuntimeError('NextGen swap: ' + str(error)) from None
        if args.partition is not None:
            if not owned('container', plan['names']['gateway']):
                raise RuntimeError('Start the primary maps and Gateway before adding a capacity-test map.')
            psql(plan['databaseName'], 'SELECT 1;')
        else:
            names = {plan['names']['gateway'], plan['names']['director']}
            cold = not any(state not in {'created', 'exited', 'stopped', 'configured'} and
                           (name in names or name.startswith(prefix + '-game-'))
                           for name, (state, _) in container_states().items())
            database(plan, assets, template, repair_existing=cold)
            sietches.sync_database(sys.modules[__name__], plan['databaseName'], world_template(), sietches.settings(PRIVATE))
            try:
                if base_backup_guard.preference(PRIVATE):
                    base_backup_guard.change(PRIVATE, lambda sql: psql(plan['databaseName'], sql, user='postgres'),
                                             True, save=False)
            except (OSError, RuntimeError, ValueError, subprocess.SubprocessError):
                print("Stored-base protection could not be reapplied. Check Server Settings.", file=sys.stderr)
        launch(plan, template, requested)
        return
    database(plan, assets, template, database_name=args.fresh_database or 'dune')
    if args.phase == 'connections':
        tls = ensure_tls(PRIVATE / 'tls', plan['names']['rmq-game'], plan['profile']['address'])
        connections(plan, template, tls)


if __name__ == '__main__':
    main()
