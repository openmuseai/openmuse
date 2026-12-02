#!/usr/bin/env python3
"""Dedicated gVisor network when OpenSandbox's nftables sidecar is unsupported.
Run as host administrator before enabling the gateway. Existing networks are not
modified; only this labelled bridge and its source-scoped chains are managed.
"""
import json, os, subprocess
from pathlib import Path

NETWORK = 'openmuse-agent104'
SUBNET = '172.30.104.0/24'
GATEWAY = '172.30.104.1'
INPUT = 'OMC104_INPUT'
FORWARD = 'OMC104_FORWARD'
LABEL = 'com.openmuse.scope'

def run(*args, check=True):
    return subprocess.run(args, text=True, capture_output=True, check=check)

def main():
    if os.geteuid() != 0:
        raise RuntimeError('Host administrator required')
    inspected = run('docker', 'network', 'inspect', NETWORK, check=False)
    if inspected.returncode:
        run('docker', 'network', 'create', '--driver', 'bridge', '--subnet', SUBNET,
            '--gateway', GATEWAY, '--label', LABEL+'=cloud104',
            '--opt', 'com.docker.network.bridge.enable_icc=false', NETWORK)
    network = json.loads(run('docker', 'network', 'inspect', NETWORK).stdout)[0]
    assert network['Labels'].get(LABEL) == 'cloud104'
    # Docker versions differ in whether an unset IPRange is omitted or empty.
    # Normalize only that default; keep rejecting unexpected ranges or fields.
    ipam = [dict(entry, IPRange=entry.get('IPRange', ''))
            for entry in network['IPAM']['Config']]
    assert ipam == [{'Subnet': SUBNET, 'IPRange': '', 'Gateway': GATEWAY}]
    assert not network['EnableIPv6']
    assert network['Options']['com.docker.network.bridge.enable_icc'] == 'false'
    assert Path('/proc/sys/net/bridge/bridge-nf-call-iptables').read_text().strip() == '1'
    # Verify existing chains before extending them; never flush an unknown chain.
    specifications = {
        INPUT: [('-m','conntrack','--ctstate','ESTABLISHED,RELATED','-j','ACCEPT'),
                ('-d',GATEWAY,'-p','tcp','-m','multiport','--dports','18752,18753','-j','ACCEPT'),
                ('-j','DROP')],
        FORWARD: [('-j','DROP')],
    }
    for chain, rules in specifications.items():
        exists = run('iptables','-w','2','-S',chain,check=False)
        if exists.returncode:
            run('iptables','-w','2','-N',chain)
            for rule in rules: run('iptables','-w','2','-A',chain,*rule)
        else:
            assert len(exists.stdout.strip().splitlines()) == len(rules)+1, 'Unexpected chain contents'
            for rule in rules: run('iptables','-w','2','-C',chain,*rule)
    for chain, target in [('INPUT', INPUT), ('DOCKER-USER', FORWARD)]:
        if run('iptables','-w','2','-C',chain,'-s',SUBNET,'-j',target,check=False).returncode:
            run('iptables','-w','2','-I',chain,'1','-s',SUBNET,'-j',target)
    print(json.dumps({'realExecution':True,'network':NETWORK,'subnet':SUBNET,
        'allowedHostTcp':[18752,18753],'otherHostTraffic':'drop',
        'forwardedTraffic':'drop','ipv6':False,'interContainerCommunication':False}))

if __name__ == '__main__':
    main()
