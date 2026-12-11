# Japanese (ja) Localization Style Guide

Conventions for the Japanese UI strings in `config/locales/**/ja.yml`. Follow
them when adding or reviewing `ja` translations so the UI reads as one voice
across the follow-up PRs for #23606.

The rules draw on the
[Microsoft Japanese Localization Style Guide](https://download.microsoft.com/download/a/8/2/a822a118-18d4-4429-b857-1b65ab388315/jpn-jpn-StyleGuide.pdf)
(Microsoft) and the
[JTF Japanese Standard Style Guide](https://www.jtf.jp/tips/styleguide) (JTF),
plus the wording that Japanese community and writing platforms already use.

## Tone

- Write for a developer community: friendly and plain, not corporate. Avoid
  stiff written-language words and heavy honorifics such as `〜でございます`
  and `〜いただけます` (Microsoft 2.1.2).
- Translate the intent, not word for word. Shorten or split sentences when the
  literal version sounds stiff (Microsoft 2.1.4).
- Leave out `あなた` / `私たち` unless the sentence is unclear without them
  (Microsoft 4.1.8).

## Sentence style

| Where | Style | Example |
|---|---|---|
| Buttons, menu items, tabs, labels, headings | Noun phrase (体言止め) or short `〜を…` | `変更を保存`, `フォロー中`, `ジェムを贈る` |
| Placeholders | Short phrase ending in `…`, no `ください` | `検索…`, `本文を入力…` |
| Messages, notices, descriptions | です・ます | `設定を更新しました。` |
| Errors that ask the user to act | `〜してください。` (Microsoft 5.3.2) | `もう一度試すか、%{email} までメールでご連絡ください。` |

Use `〜してください` only when the user actually has to do something. Do not
end every sentence with it.

End full sentences (messages, notices, empty states) with `。`. Do not add `。`
to labels, headings, placeholders, `errors.messages.*` fragments, or the
`admin_api.errors.*` API messages (their English sources have no period
either).

## Characters and spacing

- Letters and digits are half-width; Japanese punctuation and symbols are
  full-width: `、。！？：（）「」` (JTF rules 7–9).
- No space between Japanese text and numbers or units: `5分`, `4人`, `30秒前`.
- One half-width space between Japanese text and a Latin word or a
  Latin-only value such as a product name, URL, e-mail address or provider:
  `正しい URL`, `%{email} まで`, `Unicode 文字`. Do not add spaces around
  interpolations that may contain Japanese, such as `%{name}` or `%{org_name}`.
- Ellipsis: `…` (one character), not `...`.
- Use `！` sparingly, only for a celebratory moment (`ジェムを贈りました！`).
  Never in errors.
- Write months as `か月` (`3か月前`), not `ヶ月`.
- Keep the trailing long vowel in katakana words: `ユーザー`, `サーバー`,
  `フォロワー` (JTF rule 5).

## Validation errors

Rails builds full messages as `"%{attribute} %{message}"`, so every
`errors.messages.*` string starts with a particle and has no `。`:
`を入力してください`, `は整数で入力してください（符号は使えません）`. The
exceptions are messages used on their own, such as `general`, `model_invalid`
and `try_again_email`. Attribute names are still English
until `config/locales/models/ja.yml` exists, so the default format (with the
space) is kept for now. Once attribute names are translated, add
`errors.format: "%{attribute}%{message}"` to `ja.yml`.

## Relative time

Keep the meaning of `less than`, `almost` and `over` instead of rounding to
the nearest unit. For past times under a minute use `たった今`: a bare `〜以内`
reads like a future deadline in Japanese. Examples: `たった今`,
`1年近く前`, `期限切れから1分以内`, `期限まで1年以上`.

Plural `other` forms must keep `%{count}` (the i18n spec checks it), so the
rarely shown `less_than_x_seconds.other` and `less_than_x_minutes.other` stay
`%{count}秒足らず前` and `%{count}分足らず前`.

## Known limitations (code, not translation)

Some strings are put together in code with English grammar, so the Japanese
reads oddly until the code uses interpolated keys:

- `CommentsCount.jsx` and `ReactionsCount.jsx` append `s` to `core.comment` /
  `core.reaction` for counts above one, and `packs/commentsPage.js` does the
  same with `core.like` (see #24791).
- `FollowUsers.jsx` joins `core.you_are_following`, the counts and `core.and`
  with spaces, which gives `フォロー中 3人 と 2組織`.

## Glossary

| English | Japanese | Note |
|---|---|---|
| Post / article | 投稿 / 記事 | `記事` for the long-form content, `投稿` when it can be any post |
| Comment | コメント | |
| Like | いいね | Same as other Japanese platforms |
| Reaction | リアクション | |
| Bookmark (reading list) | ブックマーク | |
| Follow / Following / Follow back | フォロー / フォロー中 / フォローバック | |
| Follower | フォロワー | |
| Draft | 下書き | |
| Publish / Schedule | 公開 / 予約投稿 | |
| Notifications | 通知 | |
| Settings | 設定 | |
| Co-author | 共著者 | |
| Report abuse | 通報 | |
| Gem (favorite) | ジェム | Kept as katakana: it is Forem's name for the feature and matches the gem icon. The verb is `贈る` (give), e.g. `ジェムを贈る` |
| Billboard | ビルボード | Forem feature name, kept as katakana; `Promoted` is `プロモーション` |
| Widget | ウィジェット | |
| Traffic source | 流入元 | Common term in Japanese analytics tools |
| Read time (dashboard) | 閲覧時間 | Not `読了時間`, which means time to finish reading |
