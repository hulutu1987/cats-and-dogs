"""Request-local fuzzy matching for authorized post fields."""
import unicodedata


def _normalize(value):
    return unicodedata.normalize("NFKC", value).lower().replace("#", "")


def _term(word):
    """Compile a bounded substring matcher once, before SQLite scans a page."""
    n = len(word)
    masks = {}
    for i, ch in enumerate(word):
        masks[ch] = masks.get(ch, 0) | (1 << i)
    complete = 1 << (n - 1)
    allow_typo = n >= 4
    minimum = n - 1 if allow_typo else n
    # At most two intervening characters or one typo leave at least one of
    # three non-overlapping pieces untouched. Skip long unrelated fields in C.
    chunk = n // 3
    anchors = (word[:chunk], word[chunk:2*chunk], word[2*chunk:]) if n >= 6 else ()

    def matches(text):
        if word in text:
            return True
        if n == 1 or len(text) < minimum:
            return False
        if anchors and not any(piece in text for piece in anchors):
            return False
        # If a boundary letter is absent, the only possible match is the
        # contiguous remainder with that letter omitted.
        if word[0] not in text:
            return allow_typo and word[1:] in text
        if word[-1] not in text:
            return allow_typo and word[:-1] in text
        if n < 4 and any(ch not in text for ch in word[1:-1]):
            return False
        # A set bit i means that the first i+1 letters have matched. Each
        # state advances only from the preceding character, even on repeats.
        exact = gap1 = gap2 = 0
        typo = 1 if allow_typo else 0
        for ch in text:
            letters = masks.get(ch, 0)
            advance = (exact << 1) | 1
            gap2 = ((gap2 << 1) & letters) | gap1
            gap1 = ((gap1 << 1) & letters) | exact
            exact = advance & letters
            if allow_typo:
                # Substitute a character or omit one search letter. Insertions
                # in the text are already covered by the gap states.
                typo = ((typo << 1) & letters) | advance | (exact << 1) | 1
            if (gap1 | gap2 | typo) & complete:
                return True
        return False
    return matches


def matcher(query):
    """All words must match. A word never straddles separate post fields."""
    words = dict.fromkeys(_normalize(query).split())
    tests = [_term(word) for word in sorted(words, key=len, reverse=True)]

    def matches(*fields):
        if not tests:  # A lone hashtag must not reveal the unfiltered feed.
            return False
        texts = ["".join(_normalize(field).split()) for field in fields if field]
        return all(any(test(text) for text in texts) for test in tests)
    return matches
