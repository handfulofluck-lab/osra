### API — deleting the account on the web page without an authenticator (#2379)
- A parent whose second step is a text message can now finish the web page. After the password we send a code to the phone they sign in with; entering it deletes. Before, the page asked for an authenticator code this parent does not have.
- One unused recovery code works instead, for a parent who no longer has that phone. A phone number verified less than 24 hours ago gets no code yet.
- After a deletion on the web page, the account's address gets one mail: what was deleted, when, and where to write if it was somebody else.
