### API — an alert knows when its newest message was written

- The alert carries `newestMessage`: the time and whether the message was written or only read then. The newest is found
  by the messages' own times, so a phone that sends old messages late doesn't make them look new. It is left out while
  the time of one of the messages is not known (#1430).
