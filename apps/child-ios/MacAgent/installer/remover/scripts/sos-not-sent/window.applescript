-- The window about an SOS that was not sent. It gets its title, its sentence and the name of its button.
on run argv
	try
		activate -- in front of the Installer
	end try
	-- macOS lays the words out from left to right when its own language isn't Arabic, and has no Urdu at all. The two
	-- marks (first strong isolate, its end) keep each sentence in the order of its own language.
	set sentence to (character id 8296) & (item 2 of argv) & (character id 8297)
	display dialog sentence with title (item 1 of argv) buttons {item 3 of argv} default button 1 with icon caution giving up after 300
end run
