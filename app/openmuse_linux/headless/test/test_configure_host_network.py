import importlib.util,json,types,unittest,io
from pathlib import Path
from contextlib import redirect_stdout
from unittest.mock import patch
p=Path(__file__).resolve().parents[1]/'deploy/configure-host-network.py'
s=importlib.util.spec_from_file_location('net',p);m=importlib.util.module_from_spec(s);s.loader.exec_module(m)
class NetworkBoundaryTest(unittest.TestCase):
 def verify(self,ipam):
  network={'Labels':{m.LABEL:'cloud104'},'IPAM':{'Config':ipam},'EnableIPv6':False,'Options':{'com.docker.network.bridge.enable_icc':'false'}}
  def run(*args,**kw):
   if args[:3]==('docker','network','inspect'):return types.SimpleNamespace(returncode=0,stdout=json.dumps([network]))
   if args[:4]==('iptables','-w','2','-S'):return types.SimpleNamespace(returncode=1,stdout='')
   return types.SimpleNamespace(returncode=0,stdout='')
  with patch.object(m,'run',side_effect=run),patch.object(m.os,'geteuid',return_value=0),patch.object(m,'Path') as path:
   path.return_value.read_text.return_value='1\n'
   with redirect_stdout(io.StringIO()):m.main()
 def test_docker_omitted_empty_range(self):self.verify([{'Subnet':m.SUBNET,'Gateway':m.GATEWAY}])
 def test_docker_explicit_empty_range(self):self.verify([{'Subnet':m.SUBNET,'IPRange':'','Gateway':m.GATEWAY}])
 def test_nonempty_range_rejected(self):
  with self.assertRaises(AssertionError):self.verify([{'Subnet':m.SUBNET,'IPRange':'172.30.104.128/25','Gateway':m.GATEWAY}])
 def test_other_subnet_rejected(self):
  with self.assertRaises(AssertionError):self.verify([{'Subnet':'10.0.0.0/24','Gateway':m.GATEWAY}])
 def test_extra_allocation_rejected(self):
  with self.assertRaises(AssertionError):self.verify([{'Subnet':m.SUBNET,'Gateway':m.GATEWAY},{'Subnet':'10.0.0.0/24','Gateway':'10.0.0.1'}])
if __name__=='__main__':unittest.main()
