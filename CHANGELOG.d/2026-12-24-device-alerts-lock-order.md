### API: a device's alert and the deletion of its child no longer block each other
- A setup notice or an uninstall alert written at the same moment as the deletion of the child could make the database stop one of the two. They now lock the family, the child and the device in the same order as every other writer, so one waits for the other.
- The writer checks under that lock that the device still belongs to the same child, family and pairing. If not, it writes and sends nothing.
