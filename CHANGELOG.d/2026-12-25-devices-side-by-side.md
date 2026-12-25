### Parent app — all devices of a child side by side on the Location page (#2230)

- A child with more than one device has one block per device: name, place, age, battery, Refresh, Directions and Ring. The newest position is first, and the order stays until the page opens again or the parent refreshes. A device without a position is listed too.
- The map shows one pin per device with its name on it. Devices within 30 m of each other, or whose pins would cover each other, share one pin with their names; it parts when the parent looks closer. The pin of a position older than 30 minutes is quiet.
- A screen reader says the device with each block and each button.
- "Earlier today" and "Today's route" name the device on each line, and "entered"/"left" notices name it when the server sends it.
- With one device, or with a server that does not send the positions per device yet, the page stays as it was.
