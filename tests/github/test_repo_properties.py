"""Property contracts for the GitHub automation's pure parsers and policies."""

import json
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import unquote

import pytest
from hypothesis import example, given
from hypothesis import strategies as st
from tests.runtime import REPO_ROOT, load_script_module

repo = load_script_module("github/repo.py", "repo")
review_token = repo.review_token
ci_app = repo.ci_app

APP_SECRETS = ("RELEASE_APP_PRIVATE_KEY", "AUTO_MERGE_APP_PRIVATE_KEY")
CREATE_OPTION_POOL = [
    "--template",
    "--template=owner/t",
    "-p",
    "-p=owner/t",
    "owner/t",
    "--description",
    "d",
    "--add-readme",
    "--lang",
    "rust",
    *sorted(repo.VISIBILITIES),
]
OTHER_OPTION_POOL = ["--private", "--description", "d", "--add-readme", "--include-all-branches", "--langx=1"]
SAFE_TOKEN_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~+/=-"
UNSAFE_TOKEN_CHARS = [
    " ",
    ";",
    "&",
    "|",
    "$",
    "`",
    '"',
    "'",
    "\\",
    "(",
    ")",
    "<",
    ">",
    "\n",
    "\t",
    "*",
    "?",
    "#",
    "%",
    "!",
    ",",
    ":",
    "@",
    "^",
    "[",
    "]",
    "{",
    "}",
]
EXCLUDED_REPOSITORIES = set(json.loads((REPO_ROOT / "github/review_exclusions.json").read_text()))


def secret_reference(form: str, secret: str) -> str:
    """Build one spelling of the Actions expression that reads an App key."""
    if form == "dot":
        return f"secrets.{secret}"
    if form == "single":
        return f"secrets['{secret}']"
    if form == "spaced":
        return f"secrets[ '{secret}' ]"
    return f'secrets["{secret}"]'


# ============================================================
# repo create options
# ============================================================


@given(arguments=st.lists(st.sampled_from(CREATE_OPTION_POOL), max_size=6))
def test_create_options_require_exactly_one_exact_visibility_token(arguments: list[str]) -> None:
    visibilities = [argument for argument in arguments if argument in repo.VISIBILITIES]
    if len(visibilities) == 1:
        has_template = any(argument.split("=", 1)[0] in repo.TEMPLATE_OPTIONS for argument in arguments)
        assert repo.create_options(arguments) is has_template
    else:
        with pytest.raises(ValueError, match="exactly one"):
            repo.create_options(arguments)


@given(
    base=st.sampled_from(sorted(repo.LOCAL_OPTIONS)),
    suffix=st.one_of(st.just(""), st.builds(lambda value: f"={value}", st.text(max_size=16))),
)
def test_local_clone_options_are_rejected_in_either_spelling(base: str, suffix: str) -> None:
    with pytest.raises(ValueError, match="local clone destination"):
        repo.create_options(["--private", base + suffix])


@given(
    language=st.sampled_from(list(repo.LANGUAGE_TEMPLATES)),
    use_equals=st.booleans(),
    before=st.lists(st.sampled_from(OTHER_OPTION_POOL), max_size=4),
    after=st.lists(st.sampled_from(OTHER_OPTION_POOL), max_size=4),
)
def test_expand_language_preserves_other_options_and_appends_the_template(
    language: str, use_equals: bool, before: list[str], after: list[str]
) -> None:
    given_tokens = [f"--lang={language}"] if use_equals else ["--lang", language]
    expanded = repo.expand_language([*before, *given_tokens, *after])
    assert expanded[:-2] == [*before, *after]
    assert expanded[-2:] == ["--template", repo.LANGUAGE_TEMPLATES[language]]


@given(
    language=st.text(max_size=16).filter(lambda value: value not in repo.LANGUAGE_TEMPLATES),
    use_equals=st.booleans(),
)
def test_unknown_language_is_rejected_in_either_spelling(language: str, use_equals: bool) -> None:
    given_tokens = [f"--lang={language}"] if use_equals else ["--lang", language]
    with pytest.raises(ValueError, match="unsupported language"):
        repo.expand_language(["--private", *given_tokens])


# ============================================================
# Template renaming
# ============================================================


@given(data=st.data())
def test_manifest_template_rename_preserves_surrounding_lines(data: st.DataObject) -> None:
    filename = data.draw(st.sampled_from(["pyproject.toml", "Cargo.toml"]))
    repository_name = data.draw(st.text(alphabet="abcXYZ019-_", min_size=1, max_size=16))
    template_word = data.draw(st.text(alphabet="abcxyz", max_size=8))
    other_word = data.draw(st.text(alphabet="abcxyz", max_size=8))
    prefix = data.draw(st.lists(st.text(alphabet="abcXYZ019 =[]()-_/", max_size=12), max_size=4))
    suffix = data.draw(st.lists(st.text(alphabet="abcXYZ019 =[]()-_/", max_size=12), max_size=4))
    lines = [*prefix, f'name = "template-{template_word}"', *suffix, f'name = "template-{other_word}"']
    with TemporaryDirectory() as directory:
        tmp_path = Path(directory)
        manifest = tmp_path / filename
        manifest.write_text("\n".join(lines) + "\n")
        repo.apply_template(tmp_path, f"owner/{repository_name}")
        assert manifest.read_text().splitlines() == [
            *prefix,
            f'name = "{repository_name}"',
            *suffix,
            f'name = "template-{other_word}"',
        ]


@given(data=st.data())
def test_package_and_go_template_rename_preserve_unrelated_content(data: st.DataObject) -> None:
    owner = data.draw(st.text(alphabet="abcXYZ019-", min_size=1, max_size=12))
    repository_name = data.draw(st.text(alphabet="abcXYZ019-_", min_size=1, max_size=16))
    other_fields = data.draw(
        st.dictionaries(
            st.text(alphabet="abcXYZ019_", min_size=1, max_size=10).filter(lambda key: key != "name"),
            st.one_of(st.text(max_size=10), st.integers(), st.booleans()),
            max_size=5,
        )
    )
    other_word = data.draw(st.text(alphabet="abcxyz", max_size=8))
    line = st.builds(
        lambda head, rest: head + rest,
        st.sampled_from(["go ", "require ", "// "]),
        st.text(alphabet="abc019./-", max_size=12),
    )
    prefix = data.draw(st.lists(line, max_size=4))
    suffix = data.draw(st.lists(line, max_size=4))
    go_lines = [
        *prefix,
        "module github.com/owner/template-go",
        *suffix,
        f"module github.com/someone/template-{other_word}",
    ]
    with TemporaryDirectory() as directory:
        tmp_path = Path(directory)
        package = tmp_path / "package.json"
        package.write_text(json.dumps({"name": "template-node", **other_fields}))
        go_module = tmp_path / "go.mod"
        go_module.write_text("\n".join(go_lines) + "\n")
        repo.apply_template(tmp_path, f"{owner}/{repository_name}")
        assert json.loads(package.read_text()) == {"name": repository_name, **other_fields}
        assert go_module.read_text().splitlines() == [
            *prefix,
            f"module github.com/{owner}/{repository_name}",
            *suffix,
            f"module github.com/someone/template-{other_word}",
        ]


# ============================================================
# Review tokens
# ============================================================


@given(arguments=st.lists(st.sampled_from(["rotate", "claude", "codex", "", "x"]), max_size=4))
@example(["rotate"])
@example(["rotate", "codex"])
@example(["rotate", "claude", "codex"])
@example([])
def test_requested_kinds_accepts_only_rotate_with_at_most_one_known_kind(arguments: list[str]) -> None:
    result = review_token.requested_kinds(arguments)
    if arguments == ["rotate"]:
        assert result == ["claude", "codex"]
    elif len(arguments) == 2 and arguments[0] == "rotate" and arguments[1] in review_token.REVIEWERS:
        assert result == [arguments[1]]
    else:
        assert result is None


@given(token=st.text(alphabet=SAFE_TOKEN_CHARS, min_size=1, max_size=40))
@example("-i")
@example("security")
def test_keychain_safe_token_is_passed_on_stdin_only(token: str) -> None:
    calls: list[tuple[list[str], dict[str, object]]] = []

    def fake_run(command: list[str], **kwargs: object) -> None:
        calls.append((command, kwargs))

    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(review_token.subprocess, "run", fake_run)
        review_token.store_in_keychain(review_token.CLAUDE_REVIEWER, token)
    assert len(calls) == 1
    command, called_kwargs = calls[0]
    assert command == ["security", "-i"]
    reviewer = review_token.CLAUDE_REVIEWER
    assert called_kwargs["input"] == (
        f"add-generic-password -U -a {reviewer.actions_entry} -s {reviewer.keychain_service} -w {token}\n"
    )


@given(
    prefix=st.text(alphabet=SAFE_TOKEN_CHARS, max_size=12),
    unsafe=st.sampled_from(UNSAFE_TOKEN_CHARS),
    suffix=st.text(alphabet=SAFE_TOKEN_CHARS, max_size=12),
)
def test_token_with_keychain_unsafe_characters_never_reaches_security(prefix: str, unsafe: str, suffix: str) -> None:
    calls: list[tuple[list[str], dict[str, object]]] = []

    def fake_run(command: list[str], **kwargs: object) -> None:
        calls.append((command, kwargs))

    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(review_token.subprocess, "run", fake_run)
        with pytest.raises(ValueError, match="cannot carry safely"):
            review_token.store_in_keychain(review_token.CLAUDE_REVIEWER, prefix + unsafe + suffix)
    assert calls == []


@given(
    owner=st.text(alphabet="abcXYZ019-", min_size=1, max_size=12),
    names=st.lists(
        st.one_of(
            st.text(alphabet="abcXYZ019-_", min_size=1, max_size=12),
            st.just(""),
            st.sampled_from(sorted(EXCLUDED_REPOSITORIES)),
        ),
        max_size=8,
    ),
)
def test_review_token_targets_keep_every_non_excluded_name_under_the_owner(owner: str, names: list[str]) -> None:
    outputs = iter([owner, "\n".join(names)])
    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(review_token, "output", lambda *_arguments: next(outputs))
        targets = review_token.review_token_targets()

    counts: Counter[str] = Counter()
    for target in targets:
        assert target.startswith(f"{owner}/")
        name = target[len(owner) + 1 :]
        counts[name] += 1
        assert name and name not in EXCLUDED_REPOSITORIES
    for name in set(names):
        expected = 0 if not name or name in EXCLUDED_REPOSITORIES else names.count(name)
        assert counts[name] == expected


# ============================================================
# CI Apps
# ============================================================


@pytest.mark.parametrize(
    "line",
    [
        'env: {LABEL: "build #1", APP_KEY: "${{ secrets.RELEASE_APP_PRIVATE_KEY }}"}',
        'run: echo "a #b ${{ secrets.RELEASE_APP_PRIVATE_KEY }}"',
        "env: {LABEL: 'it''s #1', APP_KEY: ${{ secrets.RELEASE_APP_PRIVATE_KEY }}}",
        r'run: echo "build \"test\" #1 ${{ secrets.RELEASE_APP_PRIVATE_KEY }}"',
        "key: ${{ secrets.release_app_private_key }}",
        "key: ${{ Secrets['Release_App_Private_Key'] }}",
    ],
)
def test_quoted_hashes_and_case_do_not_hide_secret_references(line: str) -> None:
    assert ci_app.referenced_secrets(line + " # secrets.AUTO_MERGE_APP_PRIVATE_KEY") == {"RELEASE_APP_PRIVATE_KEY"}


@given(data=st.data(), secret=st.sampled_from(APP_SECRETS))
def test_detects_only_the_referenced_app_in_a_code_line(data: st.DataObject, secret: str) -> None:
    form = data.draw(st.sampled_from(["dot", "single", "double", "spaced"]))
    prefix = data.draw(st.sampled_from(["job: ${{ ", "x: ", "(", " ", ""]))
    suffix = data.draw(st.sampled_from(["", " }}", ")", ",", " # token"]))
    noise = st.lists(st.text(alphabet="abcXYZ019: ", max_size=16), max_size=3)
    workflow = "\n".join([*data.draw(noise), f"{prefix}{secret_reference(form, secret)}{suffix}", *data.draw(noise)])
    assert ci_app.referenced_secrets(workflow) == {secret}


@given(
    secret=st.sampled_from(APP_SECRETS),
    marker=st.sampled_from(["#", "  #", "\t#", "name: CI #"]),
    form=st.sampled_from(["dot", "single", "double", "spaced"]),
    other=st.text(alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_", min_size=1, max_size=20),
)
@example(secret="RELEASE_APP_PRIVATE_KEY", marker="name: CI #", form="dot", other="0")
def test_ignores_comments_plain_mentions_and_other_secrets(secret: str, marker: str, form: str, other: str) -> None:
    lines = [
        f"{marker} {secret_reference(form, secret)}",
        f"key: {secret}",
        f"secrets.{other}",
        f"secrets.{secret}S",
        f"secrets.{secret}_OLD",
        f"secrets.{secret}-old",
        f"secrets.{secret[:-1]}",
        f"secrets['{secret}-old']",
        f"secrets['{secret}'",
        f"inputs.secrets.{secret}",
    ]
    assert ci_app.referenced_secrets("\n".join(lines)).isdisjoint(APP_SECRETS)


@given(
    item=st.dictionaries(
        st.text(max_size=10),
        st.one_of(st.text(max_size=10), st.integers(), st.booleans(), st.none()),
        max_size=5,
    )
)
def test_parse_item_round_trips_a_json_object(item: dict[str, object]) -> None:
    assert ci_app.parse_item(json.dumps(item)) == item


@given(
    raw=st.one_of(
        st.lists(st.text(max_size=10)).map(json.dumps),
        st.one_of(st.text(max_size=10), st.integers(), st.booleans(), st.none()).map(json.dumps),
        st.dictionaries(st.text(max_size=5), st.integers(), max_size=3).map(lambda item: json.dumps(item) + "!"),
    )
)
def test_parse_item_yields_no_fields_for_non_objects_and_invalid_json(raw: str) -> None:
    assert ci_app.parse_item(raw) == {}


@given(
    workflow=st.text(alphabet="abzABZ019 ._-#%+", min_size=1, max_size=24),
    owner=st.text(alphabet="abcXYZ019-", min_size=1, max_size=12),
    repository=st.text(alphabet="abcXYZ019-_", min_size=1, max_size=16),
)
def test_raw_content_quotes_the_workflow_file_name(workflow: str, owner: str, repository: str) -> None:
    endpoint, flag, accept = ci_app.raw_content(f"{owner}/{repository}", workflow)
    prefix = f"repos/{owner}/{repository}/contents/.github/workflows/"
    assert endpoint.startswith(prefix)
    assert unquote(endpoint[len(prefix) :]) == workflow
    assert " " not in endpoint and "#" not in endpoint
    assert (flag, accept) == ("-H", "Accept: application/vnd.github.raw+json")
