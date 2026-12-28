### Fixed
- **Adding a child asks for the birth year (#1372).** The new add-child screen asked for an age and worked the
  year out, which was one year too late whenever the birthday was still to come. The older dialog stored the
  current year when the field was empty. Both now ask for the year, show the years they accept, and send nothing
  until it is valid.
