#!/usr/bin/env python3
"""Fixture for scripts/task/job-page-scrape.py.

The CLI's only claim worth asserting is precision: a posting link comes back
once with a title, and a filter, a nav link and a social link do not come back
at all. The extraction is pure, so the fixture feeds it the three shapes a
browser, Firecrawl and a plain GET actually return instead of a live network.
"""

from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "job_page_scrape", ROOT / "scripts" / "task" / "job-page-scrape.py"
)
scrape = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(scrape)

LEVER = "https://jobs.lever.co/leverdemo"
LEVER_JOB = LEVER + "/8a1f0e42-7d4c-4a41-9b52-3b3c1b8c1b21"
ASHBY = "https://jobs.ashbyhq.com/acme/3f2a9b1c-2e4d-4c5b-8a6f-1d2c3b4a5e6f"
GREENHOUSE = "https://boards.greenhouse.io/acme/jobs/4567890"
WORKDAY = "https://acme.wd5.myworkdayjobs.com/External/job/Berlin/Senior-SRE_R-12345"


class TitleCleanTest(unittest.TestCase):
    def test_work_type_marker_ends_the_title(self):
        self.assertEqual(
            scrape.clean_title(
                "Sr. Customer Success Manager ST HYBRID — REGULAR FULL TIME (SALARY)ATLANTA, GEORGIA"
            ),
            "Sr. Customer Success Manager ST",
        )

    def test_greenhouse_city_list_becomes_the_location(self):
        self.assertEqual(
            scrape.split_title_location("Applied Scientist, Engineering San Francisco, CA"),
            ("Applied Scientist, Engineering", "San Francisco, CA"),
        )
        self.assertEqual(
            scrape.split_title_location(
                "Fellows Program, The Institute (Economics & Policy) London, UK; "
                "Ontario, CAN; Remote-Friendly, United States"
            ),
            (
                "Fellows Program, The Institute (Economics & Policy)",
                "London, UK; Ontario, CAN; Remote-Friendly, United States",
            ),
        )

    def test_ashby_bullet_meta_is_split_off(self):
        self.assertEqual(
            scrape.split_title_location(
                "Account Executive, Enterprise GTM • Singapore • Full time • Hybrid"
            ),
            ("Account Executive, Enterprise GTM", "Singapore"),
        )
        self.assertEqual(
            scrape.split_title_location("Staff Engineer • Remote • Full time"),
            ("Staff Engineer", "Remote"),
        )

    def test_card_line_breaks_are_not_part_of_the_title(self):
        self.assertEqual(
            scrape.split_title_location(
                "Anthropic Fellows Program, AI Safety & Security <br> <br>"
                "London, UK; Ontario, CAN; Remote-Friendly, United States"
            ),
            (
                "Anthropic Fellows Program, AI Safety & Security",
                "London, UK; Ontario, CAN; Remote-Friendly, United States",
            ),
        )

    def test_a_title_without_a_city_is_left_alone(self):
        self.assertEqual(
            scrape.split_title_location("Staff Platform Engineer"),
            ("Staff Platform Engineer", None),
        )

    def test_an_ordinary_dash_is_part_of_the_title(self):
        self.assertEqual(
            scrape.clean_title("Backend Engineer - Payments"),
            "Backend Engineer - Payments",
        )


class GluedLabelTest(unittest.TestCase):
    """Greenhouse cards put two spans together with no space between them."""

    def test_glued_work_type_becomes_the_location(self):
        self.assertEqual(
            scrape.split_title_location("Account Executive, CommercialRemote - Germany"),
            ("Account Executive, Commercial", "Remote - Germany"),
        )

    def test_glued_hybrid_with_a_city(self):
        self.assertEqual(
            scrape.split_title_location("Account Executive, StartupsHybrid - San Francisco"),
            ("Account Executive, Startups", "Hybrid - San Francisco"),
        )

    def test_a_spaced_work_type_still_splits_once(self):
        self.assertEqual(
            scrape.split_title_location("Senior Backend Engineer Remote"),
            ("Senior Backend Engineer", "Remote"),
        )


class PostingShapeTest(unittest.TestCase):
    def test_board_shapes_are_postings(self):
        for url in (LEVER_JOB, ASHBY, GREENHOUSE, WORKDAY):
            self.assertTrue(scrape.is_posting(url), url)

    def test_embedded_greenhouse_query_is_a_posting(self):
        self.assertTrue(
            scrape.is_posting("https://acme.example/careers?gh_jid=4567890")
        )

    def test_filter_links_are_not_postings(self):
        self.assertFalse(scrape.is_posting(LEVER + "?location=Berlin"))
        self.assertFalse(scrape.is_posting(LEVER + "?workplaceType=remote"))

    def test_nav_and_policy_paths_are_not_postings(self):
        for url in (
            "https://acme.example/privacy",
            "https://acme.example/login",
            "https://acme.example/cookies",
        ):
            self.assertFalse(scrape.is_posting(url), url)

    def test_third_party_links_are_not_postings(self):
        self.assertFalse(scrape.is_posting("https://www.linkedin.com/jobs/view/123"))
        self.assertFalse(scrape.is_posting("mailto:jobs@acme.example"))


class AnchorExtractionTest(unittest.TestCase):
    def test_same_posting_twice_is_one_job(self):
        jobs = scrape.from_anchors(
            [
                (LEVER_JOB, "Senior Site Reliability Engineer"),
                (LEVER_JOB + "?utm_source=x", "Senior Site Reliability Engineer"),
                (LEVER_JOB + "/", "Senior Site Reliability Engineer"),
            ],
            LEVER,
        )
        self.assertEqual(len(jobs), 1)
        self.assertEqual(jobs[0]["url"], LEVER_JOB)

    def test_nav_label_falls_back_to_the_slug(self):
        jobs = scrape.from_anchors([(GREENHOUSE, "Apply")], LEVER)
        self.assertEqual(len(jobs), 1)
        self.assertEqual(jobs[0]["title"], "4567890")

    def test_relative_href_is_resolved(self):
        jobs = scrape.from_anchors([("/jobs/4567890", "Platform Engineer")], LEVER)
        self.assertEqual(jobs[0]["url"], "https://jobs.lever.co/jobs/4567890")

    def test_filter_anchor_is_dropped(self):
        jobs = scrape.from_anchors([(LEVER + "?location=Berlin", "Berlin")], LEVER)
        self.assertEqual(jobs, [])


class AssetAndBoundaryTest(unittest.TestCase):
    def test_logo_with_a_uuid_filename_is_not_a_posting(self):
        logo = (
            "https://lever-client-logos.s3.amazonaws.com/"
            "0f0b0ae7-7dd3-4484-97cf-73a6eb91be08-1486498104340.png"
        )
        self.assertFalse(scrape.is_posting(logo))

    def test_uuid_must_end_the_path(self):
        self.assertFalse(
            scrape.is_posting(LEVER + "/58db3f8e-b108-47d1-9e6e-87a1712497cd.html")
        )
        self.assertTrue(
            scrape.is_posting(LEVER + "/58db3f8e-b108-47d1-9e6e-87a1712497cd")
        )


class LeverCardMarkdownTest(unittest.TestCase):
    """The shape Firecrawl actually returns for a Lever board."""

    BLOCK = "\n".join(
        [
            "[![Lever Demo 2 logo](https://lever-client-logos.s3.amazonaws.com/0f0b0ae7-7dd3-4484-97cf-73a6eb91be08-1486498104340.png)](https://www.lever.co/)",
            "",
            "Sales",
            "",
            f"[Apply]({LEVER_JOB})",
            "",
            f"[**Sales Engineer AH** \\\nRemote — Regular Full Time (Salary)Atlanta, Georgia / Arlington, TX / Boston, MA]({LEVER_JOB}",
        ]
    )

    def test_title_and_location_come_from_the_card_not_the_uuid(self):
        jobs = scrape.from_markdown(self.BLOCK, LEVER)
        self.assertEqual(len(jobs), 1)
        self.assertEqual(jobs[0]["title"], "Sales Engineer AH")
        self.assertEqual(
            jobs[0]["location"], "Atlanta, Georgia / Arlington, TX / Boston, MA"
        )
        self.assertEqual(jobs[0]["url"], LEVER_JOB)


class MarkdownExtractionTest(unittest.TestCase):
    def test_link_plus_next_line_location(self):
        markdown = "\n".join(
            [
                "# Open roles",
                "[](https://jobs.lever.co/acme?workplaceType=remote)",
                f"[Senior SRE]({LEVER_JOB})",
                "Berlin, Germany",
                "[Apply](https://jobs.lever.co/acme/login)",
            ]
        )
        jobs = scrape.from_markdown(markdown, LEVER)
        self.assertEqual(len(jobs), 1)
        self.assertEqual(jobs[0]["title"], "Senior SRE")
        self.assertEqual(jobs[0]["location"], "Berlin, Germany")


class JsonLdTest(unittest.TestCase):
    def test_single_and_list_objects(self):
        one = {
            "@type": "JobPosting",
            "title": "Staff Platform Engineer",
            "url": WORKDAY,
        }
        html = (
            '<script type="application/ld+json">'
            + json.dumps(one)
            + "</script>"
            + '<script type="application/ld+json">'
            + json.dumps([{"@type": "Organization"}, one | {"title": "Second"}])
            + "</script>"
        )
        titles = [job["title"] for job in scrape.from_jsonld(html)]
        self.assertEqual(titles, ["Staff Platform Engineer", "Second"])

    def test_malformed_blob_is_skipped(self):
        html = '<script type="application/ld+json">{not json</script>'
        self.assertEqual(scrape.from_jsonld(html), [])

    def test_html_without_jsonld_falls_back_to_anchors(self):
        html = f'<html><body><a href="{GREENHOUSE}">Data Engineer</a></body></html>'
        jobs = scrape.from_html(html, LEVER)
        self.assertEqual([job["title"] for job in jobs], ["Data Engineer"])


class JsonLdLocationTest(unittest.TestCase):
    def test_address_locality_and_region(self):
        item = {"jobLocation": {"address": {"addressLocality": "Berlin", "addressRegion": "BE"}}}
        self.assertEqual(scrape.jsonld_location(item), "Berlin, BE")

    def test_a_list_of_places_takes_the_first(self):
        item = {"jobLocation": [{"address": {"addressLocality": "London"}}]}
        self.assertEqual(scrape.jsonld_location(item), "London")

    def test_telecommute_is_remote(self):
        self.assertEqual(scrape.jsonld_location({"jobLocationType": "TELECOMMUTE"}), "Remote")

    def test_no_place_is_no_location(self):
        self.assertIsNone(scrape.jsonld_location({}))

    def test_a_posting_carries_the_place_it_names(self):
        html = (
            '<script type="application/ld+json">{"@type": "JobPosting", "title": "SRE", '
            '"url": "https://job-boards.greenhouse.io/acme/jobs/1", '
            '"jobLocation": {"address": {"addressLocality": "Berlin"}}}</script>'
        )
        jobs = scrape.from_jsonld(html)
        self.assertEqual((jobs[0]["title"], jobs[0]["location"]), ("SRE", "Berlin"))


class KeyLoadingTest(unittest.TestCase):
    def test_only_named_keys_are_read(self):
        with tempfile.NamedTemporaryFile("w", suffix=".env", delete=False) as handle:
            handle.write("FIRECRAWL_API_KEY=fc-abc\nOTHER_TOKEN=seq-xyz\n# note\n")
            path = handle.name
        # `load_keys` lets the environment win over the file, so a key exported
        # on the host running the fixture replaced the seeded value.
        env = {k: v for k, v in os.environ.items() if k != "FIRECRAWL_API_KEY"}
        try:
            with mock.patch.dict(os.environ, env, clear=True):
                keys = scrape.load_keys(path, ("FIRECRAWL_API_KEY",))
        finally:
            os.unlink(path)
        self.assertEqual(keys, {"FIRECRAWL_API_KEY": "fc-abc"})


class FallbackTest(unittest.TestCase):
    def test_browser_that_cannot_open_falls_through(self):
        args = type("Args", (), {"timeout": 5, "agent_browser": "agent-browser"})()

        def refused(*_a, **_k):
            raise scrape.Unavailable("the browser could not open the page")

        def no_firecrawl(*_a, **_k):
            raise scrape.Unavailable("this fixture tests the browser -> http fallback")

        original_browser, original_http = scrape.fetch_browser, scrape.fetch_http
        original_firecrawl = scrape.fetch_firecrawl
        scrape.fetch_browser = refused
        scrape.fetch_firecrawl = no_firecrawl
        scrape.fetch_http = lambda url, timeout: (
            f'<a href="{GREENHOUSE}">Platform Engineer</a>'
        )
        try:
            jobs, used, warnings = scrape.collect(
                "https://acme.example/careers", "auto", args, {}
            )
        finally:
            scrape.fetch_browser, scrape.fetch_http = original_browser, original_http
            scrape.fetch_firecrawl = original_firecrawl
        self.assertEqual(used, "http")
        self.assertEqual(jobs[0]["title"], "Platform Engineer")
        self.assertTrue(warnings)

    def test_missing_browser_falls_through_to_http(self):
        args = type(
            "Args", (), {"timeout": 5, "agent_browser": "definitely-not-a-binary"}
        )()
        def no_firecrawl(*_a, **_k):
            raise scrape.Unavailable("this fixture tests the browser -> http fallback")

        original = scrape.fetch_http
        original_firecrawl = scrape.fetch_firecrawl
        scrape.fetch_http = lambda url, timeout: (
            f'<a href="{GREENHOUSE}">Site Reliability Engineer</a>'
        )
        scrape.fetch_firecrawl = no_firecrawl
        try:
            jobs, used, warnings = scrape.collect(LEVER, "auto", args, {})
        finally:
            scrape.fetch_http = original
            scrape.fetch_firecrawl = original_firecrawl
        self.assertEqual(used, "http")
        self.assertEqual(jobs[0]["title"], "Site Reliability Engineer")
        self.assertTrue(any(w.startswith("browser:") for w in warnings))


class RawHtmlFallbackTest(unittest.TestCase):
    """A JS board that renders nothing to markdown still ships its links."""

    BOARD = "https://jobs.ashbyhq.com/acme"
    POST_ID = "3f2a9b1c-2e4d-4c5b-8a6f-1d2c3b4a5e6f"
    HTML = (
        '<script>window.__appData = {"jobPostings": [{"id": "%s", '
        '"title": "Account Executive, Enterprise", "locationName": "Singapore"}]}</script>'
        '<a href="/acme/%s"><span>Account Executive, Enterprise</span>'
        "<span>GTM</span></a>"
    ) % (POST_ID, POST_ID)

    def test_embedded_state_carries_the_title_and_place(self):
        self.assertEqual(
            scrape.from_embedded(self.HTML),
            {self.POST_ID: ("Account Executive, Enterprise", "Singapore")},
        )

    def test_block_tags_bound_the_title_from_the_location(self):
        html = (
            f'<a href="https://job-boards.greenhouse.io/acme/jobs/4567890">'
            "<p>Manager, Support Engineering</p>"
            "<p>Remote, Canada</p></a>"
        )
        jobs = scrape.from_html(html, LEVER)
        self.assertEqual(jobs[0]["title"], "Manager, Support Engineering")
        self.assertEqual(jobs[0]["location"], "Remote, Canada")

    def test_empty_markdown_falls_back_to_the_returned_html(self):
        args = type("Args", (), {"timeout": 5, "agent_browser": "agent-browser"})()

        original = scrape.fetch_firecrawl
        scrape.fetch_firecrawl = lambda *_a, **_k: ("", self.HTML)
        try:
            jobs, used, warnings = scrape.collect(self.BOARD, "firecrawl", args, {})
        finally:
            scrape.fetch_firecrawl = original
        self.assertEqual(used, "firecrawl")
        self.assertEqual(warnings, [])
        self.assertEqual(jobs[0]["title"], "Account Executive, Enterprise")
        self.assertEqual(jobs[0]["location"], "Singapore")
        self.assertEqual(jobs[0]["url"], self.BOARD + "/" + self.POST_ID)

    def test_firecrawl_asks_for_markdown_and_html(self):
        captured = {}

        class Response:
            def __enter__(self):
                return self

            def __exit__(self, *_exc):
                return False

            def read(self):
                return json.dumps({"data": {"markdown": "", "rawHtml": "<html></html>"}}).encode()

        def opener(request, timeout=None):
            captured["body"] = json.loads(request.data)
            return Response()

        with mock.patch.object(scrape.urllib.request, "urlopen", opener):
            markdown, raw_html = scrape.fetch_firecrawl(LEVER, 5, "", "")
        self.assertEqual(captured["body"]["formats"], ["markdown", "rawHtml"])
        self.assertEqual((markdown, raw_html), ("", "<html></html>"))


if __name__ == "__main__":
    unittest.main()
