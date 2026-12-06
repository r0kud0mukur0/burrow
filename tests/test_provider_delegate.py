"""Run on Linux (the workspace runtime platform): python3 -m unittest discover -s tests -p test_provider_delegate.py."""
import importlib.util
import json
import os
from pathlib import Path
import unittest
import tempfile
import subprocess
from unittest.mock import patch

path=Path(__file__).resolve().parents[1]/'crates/harness-server/src/provider_delegate.py'
spec=importlib.util.spec_from_file_location('delegate',path)
bridge=importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class DelegateTests(unittest.TestCase):
    def test_all_routes_accept_only_bounded_context(self):
        for provider in bridge.PROVIDERS:
            bridge.validate(provider,'Review the supplied function.')
        for provider,prompt in [('shell','task'),('codex',''),('claude','é'*24001)]:
            with self.assertRaises(ValueError):bridge.validate(provider,prompt)

    def test_recursive_delegation_blocked(self):
        with patch.dict(os.environ,{'HARNESS_DELEGATION_CHILD':'1'}):
            for provider in bridge.PROVIDERS:
                with self.assertRaises(ValueError):bridge.validate(provider,'task')

    def test_claude_auth_errors_are_not_success(self):
        self.assertEqual(bridge.parse_result('claude',json.dumps({'subtype':'success','result':'answer'})),'answer')
        with self.assertRaises(RuntimeError):
            bridge.parse_result('claude',json.dumps({'is_error':True,'result':'Not signed in'}))

    def test_codex_failure_and_final_answer(self):
        events=[{'type':'thread.started','thread_id':'id'},{'type':'item.completed','item':{'type':'agent_message','text':'answer'}}]
        self.assertEqual(bridge.parse_result('codex','\n'.join(map(json.dumps,events))),'answer')
        with self.assertRaises(RuntimeError):bridge.parse_result('codex',json.dumps({'type':'turn.failed','error':'quota'}))

    def test_chat_mode_has_no_tools_and_takes_a_long_transcript(self):
        claude=bridge.command('claude','chat');codex=bridge.command('codex','chat')
        self.assertEqual(claude[claude.index('--tools')+1],'');self.assertEqual(claude[claude.index('--max-turns')+1],'1')
        self.assertIn('shell_tool',codex);self.assertIn('read-only',codex)
        long='x'*100000
        with patch.object(bridge,'execute',return_value=(0,json.dumps({'subtype':'success','result':'hi'}),'')) as run:
            self.assertEqual(bridge.chat('claude',long),'hi')
            self.assertTrue(run.call_args[0][1].startswith('You are the assistant in a Burrow chat'))
        with self.assertRaises(ValueError):bridge.chat('deepseek','hello')
        with self.assertRaises(ValueError):bridge.chat('codex','x'*(bridge.MAX_CHAT+1))
        with patch.object(bridge,'execute',return_value=(1,'','boom')):
            with self.assertRaisesRegex(RuntimeError,'signed in'):bridge.chat('codex','hello')

    def test_kimi_prompt_goes_in_one_argument_and_text_comes_back(self):
        argv=bridge.command('kimi','chat','kimi-for-coding')
        self.assertTrue(argv[0].endswith('/kimi'));self.assertIn('text',argv);self.assertEqual(argv[argv.index('-m')+1],'kimi-for-coding')
        with patch.object(bridge,'execute',return_value=(0,'Hello from Kimi'+chr(10),'thinking...')) as run:
            self.assertEqual(bridge.chat('kimi','x'*200000),'Hello from Kimi')
            sent=run.call_args[0][0]
            self.assertEqual(sent[-2],'-p');self.assertLessEqual(len(sent[-1].encode()),bridge.KIMI_ARG_BYTES)
            self.assertTrue(sent[-1].endswith('x'),'a chat keeps its latest turns');self.assertEqual(run.call_args[0][1],'')
        with patch.object(bridge,'execute',return_value=(0,'   ','')):
            with self.assertRaisesRegex(RuntimeError,'no answer'):bridge.chat('kimi','hi')
        with self.assertRaises(ValueError):bridge.with_effort(bridge.command('kimi'),'kimi','high')

    def test_named_accounts_use_their_own_folder(self):
        with tempfile.TemporaryDirectory() as home, patch.dict(os.environ,{},clear=False), patch.object(bridge.Path,'home',return_value=Path(home)):
            bridge.use_account('codex','work')
            self.assertEqual(os.environ['CODEX_HOME'],str(Path(home)/'.local/state/harness/accounts/codex/work'))
            self.assertTrue(Path(os.environ['CODEX_HOME']).is_dir())
            bridge.use_account('claude','main');self.assertNotIn('CLAUDE_CONFIG_DIR',os.environ)
            for bad in ('../x','Work','a b','x'*21):
                with self.assertRaises(ValueError):bridge.use_account('claude',bad)
            with self.assertRaises(ValueError):bridge.use_account('deepseek','work')

    def test_chat_effort_and_burrow_tools_only(self):
        c=bridge.chat_command('claude','claude-opus-5-5',None,'max')
        self.assertEqual(c[1:3],['--effort','max'])
        x=bridge.chat_command('codex',None,None,'high')
        self.assertIn('model_reasoning_effort="high"',x);self.assertEqual(x[-1],'-')
        with self.assertRaises(ValueError):bridge.chat_command('codex',None,None,'max')
        proxy=['python3','/x/delegate.py','toolproxy','/tmp/b.json']
        c=bridge.chat_command('claude',None,proxy)
        cfg=json.loads(c[c.index('--mcp-config')+1])
        self.assertEqual(cfg['mcpServers']['burrow']['args'],proxy[1:])
        self.assertEqual(c[c.index('--allowedTools')+1],'mcp__burrow');self.assertEqual(c[c.index('--tools')+1],'')
        self.assertNotIn('--safe-mode',c);self.assertIn('--strict-mcp-config',c);self.assertEqual(c[c.index('--setting-sources')+1],'local')
        self.assertIn('--safe-mode',bridge.chat_command('claude',None,None))
        x=bridge.chat_command('codex',None,proxy,'low')
        self.assertIn('mcp_servers.burrow.args='+json.dumps(proxy[1:]),x);self.assertIn('mcp_servers.burrow.default_tools_approval_mode="approve"',x);self.assertIn('shell_tool',x);self.assertEqual(x[-1],'-')

    def test_tool_bridge_secret_is_private_and_leaves_the_environment(self):
        with tempfile.TemporaryDirectory() as d:
            with patch.dict(os.environ,{'HARNESS_TOOL_BRIDGE_URL':'http://harness-provider.internal/v1/provider-bridge/tools','HARNESS_TOOL_BRIDGE_TOKEN':'htb_abc','http_proxy':'http://10.88.0.1:3128'}):
                proxy=bridge.tool_bridge(d)
                self.assertNotIn('HARNESS_TOOL_BRIDGE_TOKEN',os.environ)
            secret=Path(proxy[-1]);self.assertEqual(secret.stat().st_mode & 0o777,0o600)
            self.assertEqual(json.loads(secret.read_text())['token'],'htb_abc')
            self.assertEqual(json.loads(secret.read_text())['proxy'],'http://10.88.0.1:3128')
            self.assertNotIn('htb_abc',' '.join(proxy))
            with patch.dict(os.environ,{'HARNESS_TOOL_BRIDGE_URL':'u','HARNESS_TOOL_BRIDGE_TOKEN':'nope'}):
                self.assertIsNone(bridge.tool_bridge(d))

    def test_worker_permissions_and_no_shell_interpolation(self):
        claude=bridge.command('claude');codex=bridge.command('codex')
        self.assertIn('--safe-mode',claude)
        self.assertEqual(claude[claude.index('--tools')+1],'')
        self.assertIn('--ignore-user-config',codex)
        self.assertEqual(codex[codex.index('--sandbox')+1],'read-only')
        self.assertIn('shell_tool',codex)
        self.assertEqual(codex[-1],'-')

    def test_mcp_discovery_and_unknown_tool(self):
        result=bridge.rpc({'method':'tools/list'})
        self.assertEqual(result['tools'][0]['inputSchema']['properties']['provider']['enum'],list(bridge.PROVIDERS))
        with self.assertRaises(ValueError):bridge.rpc({'method':'tools/call','params':{'name':'shell'}})

    def test_mcp_returns_provider_errors(self):
        with patch.object(bridge,'ask',side_effect=RuntimeError('not signed in')):
            result=bridge.rpc({'method':'tools/call','params':{'name':'delegate_agent','arguments':{'provider':'claude','prompt':'task'}}})
            self.assertTrue(result['isError'])
            self.assertIn('not signed in',result['content'][0]['text'])

    def test_work_mode_can_edit_and_test_and_reports_real_results(self):
        replies=iter([json.dumps({'action':'shell','command':"printf 'print(2+2)\\n' > proof.py && python3 proof.py"}),
                      json.dumps({'action':'done','summary':'Created and executed proof.py.'})])
        with tempfile.TemporaryDirectory() as root, patch.object(bridge,'local_answer',side_effect=lambda *_:next(replies)):
            result=json.loads(bridge.deepseek_work('Create a proof file and test it.',root))
            self.assertEqual(result['status'],'completed')
            self.assertTrue((Path(root)/'proof.py').is_file())
            self.assertEqual(result['steps'][0]['exit_code'],0)
            self.assertEqual(result['steps'][0]['stdout'].strip(),'4')

    def test_worker_budget_and_failures_are_not_claimed_as_success(self):
        with tempfile.TemporaryDirectory() as root, patch.object(bridge,'local_answer',return_value=json.dumps({'action':'shell','command':'exit 9'})):
            result=json.loads(bridge.deepseek_work('Task',root))
            self.assertEqual(result['status'],'incomplete')
            self.assertEqual(len(result['steps']),8)
            self.assertTrue(all(step['exit_code']==9 for step in result['steps']))
        with tempfile.TemporaryDirectory() as root, patch.object(bridge,'local_answer',return_value='not JSON'):
            self.assertEqual(json.loads(bridge.deepseek_work('Task',root))['status'],'incomplete')

    def test_work_commands_are_explicit_and_workspace_is_required(self):
        self.assertIn('workspace-write',bridge.command('codex','work'))
        self.assertIn('Read,Glob,Grep,Edit,Write,Bash',bridge.command('claude','work'))
        with patch.object(Path,'cwd',return_value=Path('/tmp')):
            with self.assertRaises(ValueError):bridge.workspace()

    def test_command_deadline_cancels_process(self):
        with tempfile.TemporaryDirectory() as root:
            with self.assertRaises(subprocess.TimeoutExpired):
                bridge.execute(['/bin/sh','-c','sleep 30'],'',root,1)


if __name__=='__main__':unittest.main()
