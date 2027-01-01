# Deck boxes and what's on a card

**Status:** first build, 2026-12-31, branch `feat/deck-boxes` (off `main` 56a91db). Answers #195 and
#197.

## What a user gets

- **Deck boxes** in the tin, under the dividers: a cardboard box with a name and a colour, a
  symbol or one of the deck's own cards on the front. It opens to the deck laid out by kind, copies
  in one pile (`DeckLayoutView`, `DeckPile`); a list and a grid are in its menu. A box holds up to 60 cards, all of them copies
  you own. One copy is in one box: putting it in another takes it out of the first.
- **A deck list** for each box: what the deck should have, owned or not. Every line says how many
  are here, how many more are in your tin, how many are in another box and how many are left to get.
  A box with a list and no cards is a deck you're planning.
- **Lists in and out**: paste the plain-text list Pokémon TCG Live and most deck sites use, share
  yours the same way, or share it as a link.
- **Disband**: the box goes, its cards go back to No divider, and Undo refills it.
- **On a card's screen**: abilities, attacks, a Trainer's rules, weakness, resistance and retreat;
  the Pokémon's other cards with moves this one doesn't have; and **Add to…** your tin, a deck box or
  the wishlist.
- **Flip through** a set or a Pokémon's cards as a stack, the way a divider already could.

## The model: a deck box is a divider

`CardGroup.deck: DeckBox?` (`Collection/DeckBox.swift`): `cover`, `symbol`, `color`, `list`.

A copy already has exactly one `groupId`, so "in one deck at a time" needs no rule of its own, and
moving, bulk edit, undo, backup, sync and CSV carry a box with no new plumbing. A second store of
"which copies are in which deck" would have had to be kept true through every one of those.

It is a real `Optional`, for the reason `CardGroup.rule` is: a tin written before it must decode.

| | What happens |
|---|---|
| A 1.0.8 backup opened here | Restores as before. No box in it. |
| A backup from here opened in 1.0.8 | Each box shows as an ordinary divider holding its cards. |
| Sync with a phone on 1.0.8 | Same, and `SyncCodec.carryingUnknownFields` keeps the box when that phone edits the divider. |
| Backup format | Unchanged: a box is part of a divider, so there is no new section and no new `schemaVersion`. |
| CSV | A box exports as its name in the divider column, and imports as an ordinary divider. |

## Rules

- **60.** `Deck.room`. "Add cards", "Add to…", "Put in the ones you have" stop at 60; "Move to…" says
  why it won't. Editing one card's own form can still go past it, and the box then says how many over.
  The four-of-a-name rule and what's legal in a format are not checked: formats rotate, the catalog
  doesn't know them all, and playing at home doesn't need them.
- **What can go in.** Copies you still have, that aren't graded and aren't away (`Deck.isPlayable`).
- **Basic energy isn't "to get".** Most players don't log it, so a line of Fire Energy never counts as
  missing, never goes to the wishlist with the rest, and has no empty pile; the deck says "Basic energy
  isn't counted unless you log it." Copies you did log count as owned. Special energy is a card like any
  other. Worked out from the card (`Deck.isBasicEnergy`), nothing is stored.
- **Which copies count for a line.** `Deck.playKey`: a Trainer or an Energy is its name; a Pokémon is
  its name, HP and moves, because two cards called Abra are different cards when their moves are. The
  exact print goes first, then any other print of the same card. No copy counts twice
  (`DeckStatus.of`).
- **Moving keeps the facts.** Taking two of a stack of four splits it (`CopySplit.take`): photos, a
  cert number and a pocket stay with the part that has them, and the price paid is divided.

## Text lists

`Collection/DeckListText.swift`. Written as

    Pokémon: 7
    4 Abra MEW 63
    …
    Total Cards: 60

Reading is forgiving: a name on its own, `4x`, `PH` after a number, any headings or none. Set codes
come from `Catalog/SetCodes.swift` (TCG Live's code for each set, from TCGdex's public data, plus the
promo and gallery spellings people paste). A line whose print isn't in the catalog uses another print
of that name and says so; a line that names no card is listed as left out. A set newer than the table
is written by name alone, so add its code when a set ships.

## Links

A snapshot link of kind `deck` (SHARING.md): the list rides in the link, nothing is uploaded. If it
doesn't fit, the app offers the text instead of half a deck. Opening one offers to make a deck box
with that list; it adds no card to your tin.

## Not built

- **Browsing other people's decks, or suggested ones.** It needs a public service with accounts,
  moderation and storage. Ruled out in Tomas's plan on #193.
- **Living deck links**, which update when the list does.
- **A deck box in the CSV.** Above.
