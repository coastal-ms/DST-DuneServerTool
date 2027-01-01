"""Native Funcom component adapters for the owned Podman world."""
from pathlib import Path
import re
import director_settings
import memory_swap
from map_demand import director_config, restores_stock_deep_desert, uses_fixed_deep_desert


DIRECTOR_CONFIG_PATH = director_settings.CONFIG_PATH


def service_specs(plan,template,credentials,transfer_settings=None,director_source=None):
    identity=credentials['worldId']
    if not re.fullmatch(r'sh-[a-z0-9-]+',identity): raise ValueError('Invalid self-host world identity.')
    player_address = plan['profile'].get('publicAddress', plan['profile']['address'])
    common={
        'BATTLEGROUP':identity,'BATTLEGROUP_NAME':identity,'FARM_NAME':identity,
        'BATTLEGROUP_DISPLAY_NAME':identity,'BATTLEGROUP_TITLE':plan['profile']['name'],
        'BATTLEGROUP_REGION_NAME':plan['profile']['region'],
        'FuncomLiveServices__ServiceAuthToken':credentials['token'],
        'FuncomLiveServices__RmqTlsEnabled':'true',
        'RMQ_HTTP_TOKEN_AUTH_SECRET':credentials['rmqSecret'],
        'fls-apikey':credentials['apiKey'],
        'HOST_DATACENTER_ID':plan['profile'].get('datacenterId', 'dune-testing'),'HOST_DATACENTER_IP_ADDRESS':player_address,
        'KUBERNETES_SERVICE_HOST':'127.0.0.1',
        'KUBERNETES_SERVICE_PORT':'9','KUBERNETES_SERVICE_PORT_HTTPS':'9',
        'DOTNET_HOSTBUILDER__RELOADCONFIGONCHANGE':'false',
    }
    database={'Database_address':plan['databaseName']+':5432','Database_name':'dune',
              'Database_user':'dune','Database_password':credentials['dbPassword']}
    rmq_args=['--RMQGameHostname='+plan['names']['rmq-game'],'--RMQGamePort=5672',
              '--RMQAdminHostname='+plan['names']['rmq-admin'],'--RMQAdminPort=5672']
    ca={'usr/local/share/ca-certificates/dst-connection.crt':{'data':credentials['tls']['ca.pem']},
        'run/secrets/kubernetes.io/serviceaccount/ca.crt':{'data':credentials['tls']['ca.pem']},
        'run/secrets/kubernetes.io/serviceaccount/token':{'data':'dst-native-no-kubernetes-api','mode':0o400},
        'run/secrets/kubernetes.io/serviceaccount/namespace':{'data':identity}}
    def wrapper(command, setup=''):
        # Funcom's small .NET images include the trust bundle but omit the
        # distribution's update-ca-certificates utility. Build a public bundle
        # for this process without adding a package manager or changing stock CA.
        return {'data':'#!/bin/sh\nset -eu\n'
                'cat /etc/ssl/certs/ca-certificates.crt /usr/local/share/ca-certificates/dst-connection.crt > /tmp/dst-ca-bundle.pem\n'
                'export SSL_CERT_FILE=/tmp/dst-ca-bundle.pem\n'
                'export REQUESTS_CA_BUNDLE=/tmp/dst-ca-bundle.pem\n'
                'export CURL_CA_BUNDLE=/tmp/dst-ca-bundle.pem\n'
                +setup+'exec '+command+' "$@"\n','mode':0o555}
    director_ini = director_source if director_source is not None else director_settings.overlay(
        director_settings.stock_settings(template), transfer_settings or {})
    director_env={}
    director_files={}
    scaler=credentials.get('scaler')
    if scaler:
        port=str(scaler['port'])
        director_env={'KUBERNETES_SERVICE_HOST':scaler['hostname'],'KUBERNETES_SERVICE_PORT':port,
                      'KUBERNETES_SERVICE_PORT_HTTPS':port,'DST_DIRECTOR_SCALING':'1'}
        director_files={
            'run/secrets/kubernetes.io/serviceaccount/ca.crt':{'data':scaler['ca']},
            'run/secrets/kubernetes.io/serviceaccount/token':{'data':scaler['token'],'mode':0o400},
        }
        director_ini=director_config(
            director_ini, {row['map'] for row in plan['maps']}, fixed_deep_desert=uses_fixed_deep_desert(template),
            stock_deep_desert=restores_stock_deep_desert(template),
        )
    login_setup = (
        'if [ -z "${SERVER_LOGIN_PASSWORD_SECRET:-}" ]; then\n'
        '  SERVER_LOGIN_PASSWORD_SECRET=$(cat /dst-director-login.secret)\n'
        '  export SERVER_LOGIN_PASSWORD_SECRET\n'
        'fi\n'
    )
    director_files['dst-director-login.secret'] = {'data': credentials['directorLogin'], 'mode': 0o400}
    result={
        'director':{'environment':{**common,**director_env,**database,'ASPNETCORE_URLS':'http://0.0.0.0:11717'},
                    'command':rmq_args,'entrypoint':['/dst-component.sh'],
                    'ports':[{'container':11717,'host':plan['ports']['director'],'ip':'127.0.0.1'}],
                    'files':{**ca,**director_files,'dst-component.sh':wrapper('./Director', login_setup),
                             DIRECTOR_CONFIG_PATH:{'data':director_ini}}},
        'text-router':{'environment':{**common,**database,'BATTLEGROUP_LANGUAGE':'en-US','ASPNETCORE_URLS':'http://0.0.0.0:5059'},
                       'command':rmq_args,'ports':[{'container':5059,'host':plan['ports']['text-router'],'ip':'127.0.0.1'}],
                       'entrypoint':['/dst-component.sh'],'files':{**ca,'dst-component.sh':wrapper('./TextRouter')}},
        'gateway':{'environment':{**common,'FuncomLiveServices__BattlegroupAuthorizationPreset':'BattlegroupInternal',
                    'DuneDatabaseInterfacePSQL_DatabaseHost':plan['databaseName']+':5432',
                    'DuneDatabaseInterfacePSQL_DatabaseName':'dune','DuneDatabaseInterfacePSQL_DatabaseUser':'dune',
                    'DuneDatabaseInterfacePSQL_DatabasePassword':credentials['dbPassword'],
                    'OnlineSubsystem_ServerName':identity,'OnlineSubsystem_DatacenterId':plan['profile']['region'],
                    'gateway_farm_api_key':credentials['apiKey'],'gateway_display_name':plan['profile']['name']},
                   'connectionAddress':player_address,
                   'command':['python','-m','service','-c','./service/configs/service.conf',
                              '--RMQGameHostname='+player_address,'--RMQGamePort='+str(plan['ports']['rmq-game']),
                              '--RMQGameHttpPort='+str(plan['ports']['rmq-game-http'])],
                   'entrypoint':['/dst-component.sh'],
                   'files':{**ca,'dst-component.sh':wrapper('env')}}
    }
    return result


def game_spec(plan,partition,credentials,bridge_address,defaults):
    game=next(row for row in plan['games'] if row['partition']==partition)
    map_info=next(row for row in plan['maps'] if row['map']==game['map'])
    identity=credentials['worldId']
    arguments=[game['map'],'-FarmRegion='+plan['profile']['region'],
               '-ini:engine:[FuncomLiveServices]:ServiceAuthToken='+credentials['token'],
               '-ini:engine:[ConsoleVariables]:server.NotificationSystem.Enabled=true',
               '-ini:engine:[FuncomLiveServices]:ServerCommandsAuthToken='+credentials['serverCommands'],
               '-RMQGameTlsEnabled=true','ServerName='+identity,'-MultiHome=0.0.0.0',
               '-ExternalAddress='+plan['profile'].get('publicAddress', plan['profile']['address']),'-DatabaseName=dune',
               '-DatabaseHost=127.0.0.1:'+str(plan['databasePort']),'-DatabaseUser=dune',
               '-DatabasePassword='+credentials['dbPassword'],'-PartitionIndex='+str(partition),
               '-ini:engine:[URL]:Port='+str(game['gamePort']),'-ini:engine:[URL]:IGWPort='+str(game['igwPort']),
               '-IGWBindAddress='+bridge_address,'-battlegroup-director-url=127.0.0.1:'+str(plan['ports']['director']),
               '--RMQGameHostname=127.0.0.1','--RMQGamePort='+str(plan['ports']['rmq-game']),
               '--RMQAdminHostname=127.0.0.1','--RMQAdminPort='+str(plan['ports']['rmq-admin'])]
    files={'dst-game.sh':{'data':Path(__file__).with_name('native-game.sh').read_text(),'mode':0o555},
           'usr/local/share/ca-certificates/dst-connection.crt':{'data':credentials['tls']['ca.pem']}}
    # Settings are seeded only into a brand-new owned Saved volume. Later
    # updates must compare and explicitly preserve users' manual edits.
    if partition==1 and defaults:
        files['home/dune/server/DuneSandbox/Saved/UserSettings']={'directory':True,'uid':1000,'gid':65534,'mode':0o700}
    for name,data in (defaults.items() if partition==1 else []):
        if name not in {'UserEngine.ini','UserGame.ini','UserServerCustomSettings.ini'}: raise ValueError('Invalid stock settings file.')
        files['home/dune/server/DuneSandbox/Saved/UserSettings/'+name]={'data':data,'uid':1000,'gid':65534,'mode':0o600}
    return {'environment':{'POD_UID':'dst-native-'+str(partition),'POD_NAME':'dst-'+plan['projectId']+'-game-'+str(partition),
                           'POD_IP':bridge_address,'SERVER_INDEX':str(partition),'DST_MAP_SETTINGS_VERSION':'1','FARM_NAME':identity,
                           'BATTLEGROUP_NAME':identity,'BATTLEGROUP':identity,'BATTLEGROUP_DISPLAY_NAME':identity,
                           'BATTLEGROUP_TITLE':plan['profile']['name'],'FuncomLiveServices__RmqTlsEnabled':'true',
                           'FuncomLiveServices__ServiceAuthToken':credentials['token'],
                           'RMQ_HTTP_TOKEN_AUTH_SECRET':credentials['rmqSecret'],'fls-apikey':credentials['apiKey']},
            'command':arguments,'entrypoint':['/dst-game.sh'],'host_network':True,'memory':map_info['memoryBytes'],'map_name':game['map'],
            'memory_swap':memory_swap.total_limit(map_info['memoryBytes'],plan['memorySwap']) if plan.get('memorySwap') else map_info['memoryBytes'],
            'volumes':[{'name':'dst-'+plan['projectId']+'-game-'+str(partition)+'-saved',
                        'target':'/home/dune/server/DuneSandbox/Saved','mustBeNew':True}]+(
                       [{'name':'dst-'+plan['projectId']+'-game-1-saved','target':'/home/dune/server/DuneSandbox/Saved/UserSettings',
                         'subpath':'UserSettings'}] if partition!=1 else []),'files':files}
