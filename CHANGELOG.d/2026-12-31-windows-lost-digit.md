### OSRA Kids for Windows — a lost digit is no wrong PIN any more
- When another program had the front while a parent typed the PIN on the lock page, a digit could be missing, and the entry counted
  as a wrong try. Now the page asks for the PIN again and counts nothing, at most three times in a row.
- It doesn't ask again when the page had the keyboard back for ten seconds before the first digit.
- An entry that is no whole PIN, or that got no answer, doesn't begin the three times anew, and an empty field uses up none of them. So
  a program that keeps taking the keyboard can't keep a parent out.
- It also asks again when another program had the keyboard from the moment the page opened.
