"""Property contracts for esa post numbers, argument acceptance, and exact name lookup."""

import pytest
from hypothesis import example, given
from hypothesis import strategies as st
from tests.runtime import load_script_module

esa = load_script_module("zsh/esa.py", "esa_editor")

UNSAFE_POST_NUMBER_CHARS = [" ", "/", ";", ".", "-", "+", "e", "E", "_", "\n", "\t", '"', "'"]
QUIET_FLAGS = ["", "-q", "--quiet", "--no-notice"]
VALID_ES_ARGUMENTS = [[], [""], ["-q"], ["--quiet"], ["--no-notice"]]


# ============================================================
# Post numbers
# ============================================================


@given(number=st.integers(min_value=1, max_value=10**18))
def test_positive_post_numbers_round_trip_as_digit_strings(number: int) -> None:
    assert esa.post_number(number) == str(number)
    assert esa.post_number(str(number)) == str(number)


# `esa.post_number` validates with `str.isdigit()` and `int()` (`zsh/esa.py:36`),
# so Unicode decimal digits (category Nd) are accepted and returned unchanged.
@given(
    digits=st.text(
        alphabet=st.characters(categories=["Nd"], codec="utf-8"),
        min_size=1,
        max_size=6,
    ).filter(lambda value: not value.isascii() and int(value) > 0)
)
@example("١٢")
def test_non_ascii_decimal_post_numbers_round_trip(digits: str) -> None:
    assert esa.post_number(digits) == digits


@pytest.mark.parametrize(
    ("value", "message"),
    [
        ("\u0660", "post number"),  # Arabic-Indic digit zero: isdigit but int() == 0
        ("²", "invalid literal for int"),
    ],
)
def test_unicode_digits_without_a_positive_int_value_are_rejected(value: str, message: str) -> None:
    with pytest.raises(ValueError, match=message):
        esa.post_number(value)


@given(
    value=st.one_of(
        st.booleans(),
        st.integers(max_value=0),
        st.text(max_size=8).filter(lambda value: not value.isdigit()),
        st.builds(
            lambda digits, unsafe, rest: digits + unsafe + rest,
            st.text(alphabet="0123456789", max_size=6),
            st.sampled_from(UNSAFE_POST_NUMBER_CHARS),
            st.text(alphabet="0123abc", max_size=6),
        ),
    )
)
def test_non_positive_or_non_digit_post_numbers_are_rejected(value: object) -> None:
    with pytest.raises(ValueError, match="post number"):
        esa.post_number(value)


# ============================================================
# Argument acceptance
# ============================================================


@given(kind=st.sampled_from(["en", "edit"]), title=st.text(min_size=1))
def test_en_and_edit_accept_exactly_one_non_empty_value(kind: str, title: str) -> None:
    assert esa.valid_arguments(kind, [title]) is True


@given(
    kind=st.sampled_from(["en", "edit"]),
    arguments=st.one_of(st.just([]), st.just([""]), st.lists(st.text(max_size=8), min_size=2, max_size=4)),
)
def test_en_and_edit_reject_empty_or_repeated_values(kind: str, arguments: list[str]) -> None:
    assert esa.valid_arguments(kind, arguments) is False


@given(arguments=st.lists(st.text(max_size=8), max_size=1))
def test_ee_accepts_at_most_one_title(arguments: list[str]) -> None:
    assert esa.valid_arguments("ee", arguments) is True


@given(arguments=st.lists(st.text(max_size=8), min_size=2, max_size=4))
def test_ee_rejects_repeated_titles(arguments: list[str]) -> None:
    assert esa.valid_arguments("ee", arguments) is False


@given(arguments=st.sampled_from([[], [""]]))
def test_eep_accepts_only_no_arguments(arguments: list[str]) -> None:
    assert esa.valid_arguments("eep", arguments) is True


@given(
    arguments=st.one_of(
        st.lists(st.text(min_size=1, max_size=8), min_size=1, max_size=1),
        st.lists(st.text(max_size=8), min_size=2, max_size=4),
    )
)
def test_eep_rejects_any_title(arguments: list[str]) -> None:
    assert esa.valid_arguments("eep", arguments) is False


@given(arguments=st.sampled_from(VALID_ES_ARGUMENTS))
def test_es_accepts_no_arguments_or_one_quiet_flag(arguments: list[str]) -> None:
    assert esa.valid_arguments("es", arguments) is True


@given(
    arguments=st.one_of(
        st.lists(
            st.text(min_size=1, max_size=12).filter(lambda value: value not in QUIET_FLAGS),
            min_size=1,
            max_size=1,
        ),
        st.lists(st.text(max_size=8), min_size=2, max_size=4),
    )
)
def test_es_rejects_unknown_or_repeated_flags(arguments: list[str]) -> None:
    assert esa.valid_arguments("es", arguments) is False


# ============================================================
# Exact name lookup
# ============================================================


@given(data=st.data())
def test_find_post_returns_the_unique_post_with_the_exact_full_name(data: st.DataObject) -> None:
    category = data.draw(st.text(alphabet="ab_-", min_size=1, max_size=8))
    name = data.draw(st.text(alphabet="ab_-", min_size=1, max_size=8))
    others = data.draw(
        st.lists(
            st.tuples(
                st.text(alphabet="ab_-", min_size=1, max_size=8),
                st.text(alphabet="ab_-", min_size=1, max_size=8),
            ).filter(lambda pair: pair != (category, name)),
            max_size=5,
        )
    )
    number = data.draw(st.integers(min_value=1, max_value=10**9))
    position = data.draw(st.integers(min_value=0, max_value=len(others)))
    posts = [{"category": other_category, "name": other_name, "number": 1} for other_category, other_name in others]
    posts.insert(position, {"category": category, "name": name, "number": number})
    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(esa, "esa_json", lambda *_arguments: {"posts": posts})
        assert esa.find_post(f"{category}/{name}") == str(number)


@given(data=st.data())
def test_find_post_rejects_zero_or_multiple_exact_matches(data: st.DataObject) -> None:
    multiple = data.draw(st.booleans())
    category = data.draw(st.text(alphabet="ab_-", min_size=1, max_size=8))
    name = data.draw(st.text(alphabet="ab_-", min_size=1, max_size=8))
    others = data.draw(
        st.lists(
            st.tuples(
                st.text(alphabet="ab_-", min_size=1, max_size=8),
                st.text(alphabet="ab_-", min_size=1, max_size=8),
            ).filter(lambda pair: pair != (category, name)),
            max_size=5,
        )
    )
    posts = [{"category": other_category, "name": other_name, "number": 1} for other_category, other_name in others]
    if multiple:
        posts += [
            {"category": category, "name": name, "number": 1},
            {"category": category, "name": name, "number": 2},
        ]
    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(esa, "esa_json", lambda *_arguments: {"posts": posts})
        with pytest.raises(ValueError, match="uniquely"):
            esa.find_post(f"{category}/{name}")
