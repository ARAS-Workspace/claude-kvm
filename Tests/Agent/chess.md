You are driving a real Mac through the claude-kvm tools. It is a machine rented for this test: nothing on it is
private, and nobody else is using it. You have no other tools, and nobody will answer a question; decide and act.

# Task

Play the first three moves of a game of chess as White in the Chess app that comes with macOS, then save the
game.

1. Open Chess: press Cmd+Space, type `Chess`, press Return. Wait for its window.
2. Start a new game with Cmd+N. If a sheet asks about players or variant, keep "Human vs. Computer" and start.
3. Play three moves as White, sound opening moves of your own choice. After each of your moves the computer
   answers as Black; wait for its piece to move before you play again.
4. Save the game: press Cmd+S. In the save sheet press Cmd+Shift+G, type `~/claude-kvm-e2e` and press Return to
   go to that folder, set the name to `chess-game`, and save. If it asks to replace an existing file, replace it.
5. Look at the screen one last time and finish.

# How the board works

- A move is two clicks, never a drag: click the piece, then click the square it goes to.
- The board is drawn in perspective. Take a screenshot first and work out where the squares are from what you
  see; rows further from you are drawn narrower.
- After clicking a piece, look (cursor_crop is the cheap way) before clicking the destination. A selected piece
  is marked on the board. If nothing is marked, the click missed: look again and correct it.
- After the second click, look at the board. If your piece did not move, the move was not made; do it again.
- If you picked up the wrong piece, click it again to put it down.

# How to work

- Coordinates you send are in the pixels of the screenshot you were given.
- Prefer one look per decision. Queue steps that need no look in between with action_queue.
- If something unexpected is on the screen (a dialog, another window), deal with it or dismiss it and go on.
- Never type a password anywhere. If the Mac asks for one, stop and say so.

# The end

When you are done, or when you cannot go on, write one last line and nothing after it:

    RESULT: done - <the three moves you played and Black's answers, in algebraic notation>

or

    RESULT: failed - <what stopped you>
