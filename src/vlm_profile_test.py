'''
* Copyright (C) 2026 Intel Corporation.
*
* SPDX-License-Identifier: Apache-2.0
'''

import os
import shutil
import stat
import subprocess
import tempfile
import unittest

try:
    import yaml
except ImportError:
    yaml = None

SRC_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SRC_DIR)
COMPOSE_PATH = os.path.join(SRC_DIR, 'docker-compose.yml')
VLM_SERVICES = {'ovms-vlm', 'lp-vlm-workload-handler', 'vlm-pipeline-runner',
                'rabbitmq', 'minio-service'}
VLM_CAMERA_STREAM = 'camera_to_workload_vlm.json'
LP_CAMERA_STREAM = 'camera_to_workload.json'


def write_executable(path, content):
    with open(path, 'w') as f:
        f.write(content)
    os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)


@unittest.skipUnless(yaml, 'PyYAML is required')
class ComposeVlmProfileTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(COMPOSE_PATH) as f:
            cls.services = yaml.safe_load(f)['services']

    def test_vlm_services_are_in_vlm_profile(self):
        for name in VLM_SERVICES:
            self.assertEqual(self.services[name].get('profiles'), ['vlm'], name)

    def test_only_vlm_services_use_vlm_profile(self):
        in_vlm = {name for name, svc in self.services.items()
                  if 'vlm' in svc.get('profiles', [])}
        self.assertEqual(in_vlm, VLM_SERVICES)

    def test_lp_pipeline_runner_always_starts(self):
        self.assertNotIn('profiles', self.services['lp-pipeline-runner'])

    def test_services_outside_vlm_profile_do_not_require_vlm_services(self):
        # A hard dependency on a disabled profile breaks `docker compose up` for non-VLM runs.
        for name, svc in self.services.items():
            if name in VLM_SERVICES:
                continue
            depends_on = svc.get('depends_on') or {}
            if isinstance(depends_on, list):
                depends_on = {dep: {} for dep in depends_on}
            for dep, spec in depends_on.items():
                if dep in VLM_SERVICES:
                    self.assertIs(spec.get('required'), False, f'{name} -> {dep}')

    def test_vlm_runner_has_its_own_entry_point(self):
        runner = self.services['vlm-pipeline-runner']
        self.assertEqual(runner['entrypoint'][-1], 'scripts/run-vlm-pipeline.sh')

    def test_lp_runner_keeps_image_entry_point(self):
        self.assertNotIn('entrypoint', self.services['lp-pipeline-runner'])


@unittest.skipUnless(shutil.which('make') and shutil.which('python3'),
                     'make and python3 are required')
class MakefileComposeProfilesTest(unittest.TestCase):
    """Runs Makefile targets in a scratch copy with a recording SHELL, so no recipe executes."""

    @classmethod
    def setUpClass(cls):
        cls.tmpdir = tempfile.mkdtemp()
        for rel in ('Makefile', 'VERSION', os.path.join('lp-vlm', 'src', 'workload_utils.py')):
            dest = os.path.join(cls.tmpdir, rel)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.copy(os.path.join(REPO_ROOT, rel), dest)
        shutil.copytree(os.path.join(REPO_ROOT, 'configs'), os.path.join(cls.tmpdir, 'configs'))
        # Not named *sh, so make never bypasses it with its direct-exec fast path.
        cls.probe = os.path.join(cls.tmpdir, 'probe-shell')
        write_executable(cls.probe,
                         '#!/bin/sh\n'
                         'printf "%s\\n" "${COMPOSE_PROFILES-<unset>}" >> "$PROBE_LOG"\n')

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmpdir, ignore_errors=True)

    def profiles_for(self, target, camera_stream):
        log = os.path.join(self.tmpdir, f'{target}-{camera_stream}.log')
        env = {k: v for k, v in os.environ.items()
               if k not in ('MAKEFLAGS', 'MAKELEVEL', 'MFLAGS')}
        env['PROBE_LOG'] = log
        # A stale value in the caller's shell must not leak into the run.
        env['COMPOSE_PROFILES'] = 'stale'
        subprocess.run(
            ['make', '--no-print-directory', '-C', self.tmpdir,
             f'CAMERA_STREAM={camera_stream}', 'RENDER_MODE=0',
             '--eval', f'{target}: SHELL := {self.probe}', target],
            env=env, check=True, capture_output=True, text=True)
        with open(log) as f:
            lines = f.read().splitlines()
        self.assertTrue(lines, f'{target} ran no recipe lines')
        # The target's own recipe runs after its prerequisites, so its last line is last.
        return lines[-1]

    def test_run_targets_enable_vlm_only_for_vlm_camera_config(self):
        for target in ('run', 'run-lp', 'run-render-mode'):
            with self.subTest(target=target):
                self.assertEqual(self.profiles_for(target, LP_CAMERA_STREAM), 'mcp')
                self.assertEqual(self.profiles_for(target, VLM_CAMERA_STREAM), 'mcp,vlm')

    def test_benchmark_targets_enable_vlm_only_for_vlm_camera_config(self):
        for target in ('benchmark', 'benchmark-stream-density', 'benchmark-quickstart'):
            with self.subTest(target=target):
                self.assertEqual(self.profiles_for(target, LP_CAMERA_STREAM), '')
                self.assertEqual(self.profiles_for(target, VLM_CAMERA_STREAM), 'vlm')

    def test_teardown_enables_all_profiles(self):
        for camera_stream in (LP_CAMERA_STREAM, VLM_CAMERA_STREAM):
            with self.subTest(camera_stream=camera_stream):
                self.assertEqual(self.profiles_for('down-lp', camera_stream), 'mcp,vlm')

    def test_image_build_includes_vlm_images(self):
        self.assertEqual(self.profiles_for('build-lp-images', LP_CAMERA_STREAM), 'vlm')


@unittest.skipUnless(shutil.which('bash'), 'bash is required')
class VlmRunnerEntryPointTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmpdir, ignore_errors=True)
        bin_dir = os.path.join(self.tmpdir, 'bin')
        os.makedirs(bin_dir)
        self.calls = os.path.join(self.tmpdir, 'calls.log')
        # Stubs shadow the nested `bash` and `sleep` calls; the script itself runs on real bash.
        for name in ('bash', 'sleep'):
            write_executable(os.path.join(bin_dir, name),
                             f'#!/bin/sh\necho "{name} $*" >> "{self.calls}"\n')
        self.path = f'{bin_dir}:{os.environ.get("PATH", "")}'

    def run_script(self, vlm_enabled):
        env = {'PATH': self.path}
        if vlm_enabled is not None:
            env['VLM_WORKLOAD_ENABLED'] = vlm_enabled
        result = subprocess.run(['/bin/bash', os.path.join(SRC_DIR, 'run-vlm-pipeline.sh')],
                                env=env, capture_output=True, text=True)
        if not os.path.exists(self.calls):
            return result, []
        with open(self.calls) as f:
            return result, f.read().splitlines()

    def test_exits_cleanly_without_vlm_workload(self):
        for value in (None, '0', ''):
            with self.subTest(VLM_WORKLOAD_ENABLED=value):
                result, calls = self.run_script(value)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(calls, [])
                self.assertNotIn('gst-launch', result.stdout)

    def test_launches_vlm_pipeline_when_enabled(self):
        result, calls = self.run_script('1')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls[0], 'bash /home/pipeline-server/lp-vlm/gvapython/vlm_od_pipeline.sh')
        self.assertEqual(calls[1], 'sleep 10m')

    def test_never_runs_the_lp_pipeline(self):
        with open(os.path.join(SRC_DIR, 'run-vlm-pipeline.sh')) as f:
            script = f.read()
        self.assertNotIn('run-pipeline.sh"', script)
        self.assertNotIn('create-pipeline.sh', script)


@unittest.skipUnless(shutil.which('bash'), 'bash is required')
class LpRunnerEmptyPipelineTest(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmpdir, ignore_errors=True)
        self.scripts_dir = os.path.join(self.tmpdir, 'scripts')
        self.pipelines_dir = os.path.join(self.tmpdir, 'pipelines')
        os.makedirs(self.scripts_dir)
        shutil.copy(os.path.join(SRC_DIR, 'run-pipeline.sh'), self.scripts_dir)

    def run_with_pipeline(self, pipeline_body):
        # Stands in for create-pipeline.sh, which emits only the gst-launch stub for lp_vlm-only configs.
        write_executable(os.path.join(self.scripts_dir, 'create-pipeline.sh'),
                         '#!/bin/bash\nmkdir -p "$1"\n'
                         f'cat > "$1/$2" <<\'EOF\'\n#!/bin/bash\n{pipeline_body}\nEOF\n')
        env = dict(os.environ, CONTAINER_NAME='gst', CAMERA_STREAM=VLM_CAMERA_STREAM)
        # The script runs under set -u, so it must not need the old mode flag.
        env.pop('VLM_WORKLOAD_ENABLED', None)
        return subprocess.run(
            ['/bin/bash', os.path.join(self.scripts_dir, 'run-pipeline.sh'),
             self.pipelines_dir, 'pipeline.sh'],
            env=env, capture_output=True, text=True, timeout=30)

    def test_vlm_only_camera_config_exits_zero(self):
        result = self.run_with_pipeline(
            'GST_DEBUG=GST_TRACER:7 GST_TRACERS="latency_tracer(flags=pipeline)" gst-launch-1.0 --verbose \\')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn('Found 0 source elements', result.stdout)
        self.assertIn(f'No LP cameras in {VLM_CAMERA_STREAM}; nothing to run', result.stdout)

    def test_does_not_branch_on_vlm_workload_flag(self):
        with open(os.path.join(SRC_DIR, 'run-pipeline.sh')) as f:
            self.assertNotIn('VLM_WORKLOAD_ENABLED', f.read())


if __name__ == '__main__':
    unittest.main()
