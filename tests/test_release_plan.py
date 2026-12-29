import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import github_release


TAG_SHA = "a" * 40
SOURCE_SHA = "b" * 40


def upstream_responses(tag, *, verified=True):
    upstream = github_release.UPSTREAM
    release = {"tag_name": tag, "draft": False, "prerelease": False}
    return {
        f"{upstream}/releases/latest": release,
        f"{upstream}/releases/tags/{tag}": release,
        f"{upstream}/git/ref/tags/{tag}": {"object": {"type": "tag", "sha": TAG_SHA}},
        f"{upstream}/git/tags/{TAG_SHA}": {
            "tag": tag,
            "verification": {"verified": verified},
            "object": {"type": "commit", "sha": SOURCE_SHA},
        },
    }


class SourceResolutionTests(unittest.TestCase):
    def test_default_tracks_latest_stable_tag(self):
        for tag in ("8.1.6", "8.1.7"):
            with self.subTest(tag=tag), patch.object(github_release, "request", side_effect=upstream_responses(tag).__getitem__):
                source = github_release.resolve_source(None)
                self.assertEqual((source["tag"], source["tag_object"], source["commit"]), (tag, TAG_SHA, SOURCE_SHA))

    def test_explicit_release_requires_matching_signed_tag(self):
        tag = "8.1.6"
        responses = upstream_responses(tag, verified=False)
        path = f"{github_release.UPSTREAM}/git/tags/{TAG_SHA}"
        with patch.object(github_release, "request", side_effect=responses.__getitem__):
            with self.assertRaisesRegex(ValueError, "signature"):
                github_release.resolve_source(tag)
            responses[path]["verification"]["verified"] = True
            responses[path]["tag"] = "8.1.7"
            with self.assertRaisesRegex(ValueError, "signature"):
                github_release.resolve_source(tag)
            responses[path]["tag"] = tag
            self.assertEqual(github_release.resolve_source(tag)["tag"], tag)

    def test_explicit_commit_requires_official_branch_ancestry(self):
        with patch.object(github_release, "is_ancestor", return_value=False):
            with self.assertRaisesRegex(ValueError, "official development branch"):
                github_release.resolve_source(SOURCE_SHA)


class BuildPlanTests(unittest.TestCase):
    def setUp(self):
        self.tag = "8.1.7"
        self.source = {"tag": self.tag, "tag_object": TAG_SHA, "commit": SOURCE_SHA, "signature": "verified"}

    def plan(self, *, published=(), prior_attempts=0, **settings):
        with tempfile.TemporaryDirectory() as temporary:
            env = {
                "GITHUB_EVENT_NAME": "schedule",
                "GITHUB_REF": "refs/heads/main",
                "GITHUB_REPOSITORY": "example/windows-build",
                "GITHUB_SHA": "c" * 64,
                "RUNNER_TEMP": temporary,
                "CHECK_LATEST": "true",
                **settings,
            }
            archives = {"artifacts": [{"expired": False}] * prior_attempts}
            with (patch.dict(os.environ, env, clear=True),
                  patch.object(github_release, "resolve_source", return_value=self.source) as resolver,
                  patch.object(github_release, "release_at", side_effect=lambda tag: tag in published),
                  patch.object(github_release, "request", return_value=archives) as query,
                  patch.object(github_release, "outputs") as output):
                github_release.plan()
            return output.call_args.args[0], resolver.call_args.args[0], query.call_count

    def test_scheduled_retry_runs_only_missing_channel(self):
        plan, requested, _ = self.plan(published=(f"freerdp-{self.tag}",), prior_attempts=1)
        self.assertIsNone(requested)
        self.assertEqual(plan["stable_modes"], [])
        self.assertFalse(plan["publish_stable"])
        self.assertTrue(plan["publish_experimental"])
        self.assertTrue(plan["attempt"])

    def test_scheduled_retry_has_a_limit(self):
        plan, _, _ = self.plan(prior_attempts=2)
        self.assertEqual(plan["stable_modes"], [])
        self.assertFalse(plan["experimental"])
        self.assertFalse(plan["attempt"])

    def test_published_channels_skip_builds_and_attempt_lookup(self):
        stable = f"freerdp-{self.tag}"
        plan, _, queries = self.plan(published=(stable, f"{stable}-experimental"))
        self.assertEqual((plan["stable_modes"], plan["experimental"], queries), ([], False, 0))

    def test_pull_request_does_not_publish(self):
        plan, requested, _ = self.plan(CHECK_LATEST="false", GITHUB_EVENT_NAME="pull_request",
                                       REQUESTED_PUBLISH="true")
        self.assertIsNone(requested)
        self.assertEqual(plan["stable_modes"], ["static", "portable"])
        self.assertFalse(plan["publish_stable"])
        self.assertFalse(plan["publish_experimental"])
