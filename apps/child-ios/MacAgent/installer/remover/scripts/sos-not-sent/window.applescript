-- The window about an SOS that was not sent. It gets its title, its sentence and the name of its button.
on run argv
	try
		activate -- in front of the Installer
	end try
	display dialog (item 2 of argv) with title (item 1 of argv) buttons {item 3 of argv} default button 1 with icon caution giving up after 300
end run
