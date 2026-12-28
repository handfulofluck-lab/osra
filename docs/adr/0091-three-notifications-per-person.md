# ADR-0091 — Up to three notifications per person in ten minutes, and each message once

- **Status:** proposed.
- **Date:** 2026-12-25
- **Deciders:** Karim (24 December 2026: one notification per message, not again within ten minutes; 25 December 2026:
  up to three at once per person, then the summary). The rules are in #1430 (comment 8064595622). Claude built them.
- **Related:** #1430, #1139, #1029, #1981, ADR-0011 (parent notifications), ADR-0088 (seen lines).

## Context

Since 2 December only the first flagged message of a person notified; every later one in the ten minutes waited for the
summary. A parent then learned up to ten minutes late that a conversation went on. At the same time one message could
notify more than once, because a phone can read it several times: from the notification, in the open chat, and again
while the name of the chat is missing for a moment.

This replaces the rule "repeat lines from the same contact stay silent" of #1430 and keeps the rest of it.

## Decision

1. **Three places.** For one child, app and person, the first three different flagged messages in ten minutes notify at
   once. Later ones wait for the summary. The alert carries the number of places left (`noticesLeft`).
   One person can have more than one alert, because a name read from a notification and the same name read in the open
   chat stay separate (#1721). All alerts with the same cleaned name (rule 5) share the three places, the end of the ten
   minutes and the highest level told. A chat without a name counts for each alert, because nothing says who it is.
2. **The summary is only about what waited.** The alert keeps the ids of the waiting messages. `pushedCount` is now the
   number of messages that need no summary, wherever they stand. Nothing waiting means no summary.
3. **A summary is the first of the next three.** It starts the next ten minutes for every person in it.
4. **A more serious message always notifies**, also after the third. It no longer covers the ones that wait: they still
   get their summary.
5. **The same words notify once in ten minutes** and take no place. They are the same message when the name of the chat
   is the same or when one of the two reads has no name. A read without a name stands for one message only: once a named
   read has claimed it, another name with the same words is a new message. A repeat that is more serious notifies.
   Names are compared cleaned: spaces, invisible direction marks and a count like "(2 messages)" make no new name.
6. **Where a repeat goes.** Without a name it is counted on the alert that has the message. Under a name it goes to that
   person's own alert, silently. It takes no place. Was nobody with that name told yet, then the first notification
   starts the ten minutes.
7. **New people as before (#1139).** Three new people per child and app notify; second and third messages take none of
   those places. A person who only got into the summary has no places until that summary.
8. **In doubt, notify.** The words are noted after the alert is stored, so a try that broke off silences nothing. Without
   Redis there are no repeats and each alert counts for itself. Two servers that read messages of one person in the same
   moment can both notify.

The note of the words is a keyed digest in Redis for ten minutes, with digests of the names. The count of a person is
kept the same way. No words, no name, and nothing new in the database.

## Alternatives

- *Every message notifies.* A busy chat would ring dozens of times. Karim chose three.
- *The words alone decide.* Two people who write the same would be one message. Ahmed asked for the names.
- *Only a confirmed name counts as a name.* Every read of a notification counts as unconfirmed, so two people whose names
  were read there would become one. Two different names are two messages here, confirmed or not.
- *Each alert counts its own three.* One person then got six when the phone read the name in two ways (found by Codex).
- *Join the reads into one alert.* An alert would get a name without evidence (#1721).

## Consequences

- More notifications: up to three per person where there was one.
- When the phone reads one chat under two different names, the parent is told twice, as before.
- Two people without a readable name who write the same words within ten minutes are one message. It is on the alert.
- Alerts from before this change continue: whoever was notified has two places left.
- The limit of three is Karim's and stands in the code, not in a server setting.
