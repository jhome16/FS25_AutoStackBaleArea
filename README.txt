AUTO-STACK BALE AREA  (FS25, PC/Mac)
====================================

INSTALL
  Put FS25_AutoStackBaleArea.zip (still zipped) in:
  Documents\My Games\FarmingSimulator2025\mods
  Enable it for your save, then buy it in construction mode (Buildings > Sheds).

HOW IT WORKS
  Yellow posts = DROP area (12 x 4 m, runs along the front of the stack).  Green posts = STACK area (12 x 10 m).
  1. Set a bale down between the yellow posts and back away.
  2. As soon as it lands in the drop area, it's moved into the next free spot
     in the stack and held there (like bales on an autoload trailer).
     The stack fills from the far end towards the drop area, bottom layer first.
  3. Stand or drive near the areas and press the action key:
       "Release stacked bales" -> every stacked bale becomes a normal bale
                                  you can grab. (releaseFromTop="true" frees
                                  only the top bales first; the ones below free
                                  up as you take the bales above them.)
       "Start bale stacking"   -> bales still in their spots are locked again,
                                  new drops get stacked in the free spots.

  - The first bale sets the stack size. A bale of another size stays in the
    drop area (you'll see a warning) until the stack is emptied.
  - Straw, hay, silage and wrapped bales can share a stack if the size matches.
  - Bales stay normal map bales, so they save with your game like any bale.
  - SELLING: the construction screen can't select this placeable (it has no
    real building model). Instead, walk on foot to the outer left corner of the
    yellow drop area (labelled "SELL SPOT") and press the action key, then
    confirm. You get the normal sell price; any held bales are released first.
  - Universal Autoload: when a bale is stacked, every UAL trailer is told to
    forget it, so a trailer won't pull stacked bales in from a distance. If you
    park a UAL trailer right next to the stack and autoload, it can still take
    bales; they're released to normal physics so the trailer can move.

CHANGING THE LAYOUT  (autoStackBaleArea.xml)
  dropArea / stackArea: x, z = centre, width = side to side, length = front to back
  maxHeight / maxLayers: how tall stacks may get (default 3 layers)
  Bales are grabbed as soon as they enter the drop area (like base-game
    object storage). Bales still held by a spear/fork/loader are skipped, and
    bale loaders that join their bales while unloading have those joins
    removed first, so nothing gets yanked.
  requireStill="true": only take bales once they've stopped moving.
  settleTime: extra ms a bale must be in the drop area first (default 0)
  balesPerStep: bales stacked per check, checks run every 0.1 s (default 8)
  curbs enabled="true": 45 cm concrete curbs on the left and right sides of
    the stack. They slide in to touch the outermost bottom bales whenever a new
    stack starts, so round bales can't roll out sideways. Take bales from the
    front/back ends (where the flat faces are). enabled="false" removes them.
  roundBalePyramid="true": lying round bales stack as a pyramid, each upper
    bale nesting between two below it (e.g. 7-6-5 across with 1.5 m bales)
  uprightRoundBales="true": round bales stand on their flat end instead
  spacing / rowSpacing: gap side to side / front to back in m. Small negative
    values (e.g. -0.03) pack bales tighter if the models look gappy.
  floorOffset: raise the bottom layer if bales sink into a concrete pad/floor

  CURBS / WALLS: anything you put under the curbLeft and curbRight nodes in
  GIANTS Editor is treated as the wall on that side, whatever the blocks are
  called. The mod makes them solid against bales, vehicles and players, and
  slides each whole group in against the bales. Set curbs height/thickness/
  modelLength in autoStackBaleArea.xml to match your blocks.

  The posts are in autoStackBaleArea.i3d (plain text). Each post line has
  translation="x 0 z". If you resize an area, move its 4 posts to the new corners:
  x = centre x +/- (width/2 + 0.1),  z = centre z +/- (length/2 + 0.1)

KNOWN LIMITS / FIRST-TEST NOTES
  - Built without in-game testing. If something doesn't work, check
    Documents\My Games\FarmingSimulator2025\log.txt for lines mentioning
    AutoStackBaleArea and send them back to get it fixed.
  - If the game says the descVersion is out of range, change the descVersion
    number in modDesc.xml to the one used by a recently updated mod.
  - If it doesn't show up in the shop, the category/brush names in
    autoStackBaleArea.xml may need changing.
  - Released bales are full physics objects. Hundreds of them will cost FPS,
    and tall released stacks of round bales can roll; square bales stack best.
  - Placing it flattens the ground under both areas so stacks sit level
    (requireLeveling in autoStackBaleArea.xml; set it to false to skip that).
  - Bales are placed on the terrain height. Inside a shed with a raised floor,
    raise floorOffset.
  - "non-binary indexed triangle sets" and "Mesh cooking" warnings come from the
    hand-written corner posts and are harmless. To get rid of them, open
    autoStackBaleArea.i3d in GIANTS Editor (free from gdn.giants-software.com)
    and save it once; that converts the posts to the game's binary format.
  - Multiplayer: the on/off switch syncs, but warnings and the bale count
    label only show for the host.
