# We Eat Robots Brand Guidelines

A bitten robot cut from black paper, acid yellow, pink for rest, and IBM Plex for everything typed.

These guidelines show how We Eat Robots looks, for anyone who works on the app or writes about it. They give no permission to use the name or the robot. The name and the artwork are outside the MIT license, and [The Name and the Robot](../../TRADEMARKS.md) says what you may do with them.

This is version 2, December 2026.

## What is fixed

- **Fixed:** the logo artwork, the yellow, IBM Plex, and pink meaning rest. A pull request doesn't change these.
- **A default:** everything else here. Start from it, and leave it when a screen is better for it.

## Logo

<img src="../../Resources/Logo/avatar.svg" alt="The robot in black on a yellow square" width="180">

The artwork is used as drawn, in its own colors and proportions. The ground picks the version.

| Ground | Version | File in [`Resources/Logo`](../../Resources/Logo) |
|---|---|---|
| White or paper | Highlight lockup, or plain black | `lockup-highlight.svg`, `lockup-black.svg` |
| Yellow | Plain black | `lockup-black.svg` |
| Pink, on something about rest | Plain black | `lockup-black.svg` |
| Black | Dark highlight, or plain white | `lockup-highlight-dark.svg`, `lockup-white.svg` |
| A ground you don't control | Plain, black or white by contrast | `lockup-black.svg`, `lockup-white.svg` |

### Forms and smallest sizes

| Form | Use | Smallest |
|---|---|---|
| Highlight lockup | The everyday mark on a page | 40 px tall |
| Plain lockup | Small sizes, one ink, and print | 25 px tall, 6.5 mm in print |
| One-line name | Headers and graphics | Letters 14 px tall |
| Robot | Where the name is already there | 16 px tall |
| Avatar | Icons, avatars, and stickers | 16 px |

- **Clear space:** a fifth of the height on every side for the lockup and the robot, and half the letters' height for the one-line name.
- **Beside the robot:** line a neighbor up with the middle of the head, not of the whole drawing. The antenna makes the drawing taller, so the head's middle sits 13.6% of the height below the middle of the artwork.

### Never

- Stretch, recolor, or tilt the logo.
- Retype the name in a font.
- Put the highlight version on yellow, where the highlight disappears.
- Make a pink avatar, icon, or sticker. Those are always yellow.

## Robot moods

Only the eyes change. The logo, the avatar, and the app icon always have the awake robot.

| Mood | Ground | Use | File in `Resources/Logo` |
|---|---|---|---|
| Asleep, black | White, paper, or pink | A pause or an empty page | `robot-asleep-black.svg` |
| Asleep, white | Black | The same | `robot-asleep-white.svg` |
| Happy, yellow | Black only | A milestone or a thank-you, once on a piece | `robot-happy-yellow.svg` |

The sign for rest is the [cup](#icons), not the sleeping robot.

## Color

![The six colors with their values](colors.svg)

- **Yellow** is the brand, and what a piece is about.
- **Pink means rest:** rest due, rest taken, a break, or a stop. It is never a link, an emphasis, or decoration. The words are "rest due", never "rest earned".
- **Yellow and pink are fills.** They are never text or thin lines on white or paper. On black, both may be text.
- **A yellow or pink shape on white or paper has an ink edge.** Yellow and paper are about equally light, so the shape disappears without one. A highlight behind words needs no edge.
- **Ink and black:** ink for text and lines on white and paper, black for the logo and for a black ground.

### Text by ground

| Ground | Text | Secondary | Captions |
|---|---|---|---|
| White | `#111111`, 18.9:1 | `#5F5F63`, 6.4:1 | `#737377`, 4.7:1 |
| Paper | `#111111`, 15.3:1 | `#3F3C35`, 8.9:1 | `#5F5B50`, 5.5:1 |
| Yellow | `#000000`, 17.2:1 | The same | The same |
| Pink | `#000000`, 7.3:1 | The same | The same |
| Black | `#F5F5F7`, 19.3:1 | `#D1D1D6`, 13.8:1 | `#98989F`, 7.3:1 |

The cool greys belong to white pages. On paper they are too faint.

## Fills

A shape in a chart, a diagram, or a time line says what it is by its fill. There are no other colors: one more kind gets the hatch.

| Fill | Means |
|---|---|
| Yellow | What the piece is about. In the app, the interval |
| Pink | Rest |
| Ink | Everything else. In the app, other sessions |
| Hatch | One more kind |
| Empty | Ahead, or nothing |
| Dashed edge | A forecast or a plan |

<img src="../help/img/running.png" alt="A running interval in the app, with its time bar in yellow and ink" width="480">

## Paper, corners, and lines

- **Paper** is the ground of what the brand draws. **White** is for reading pages, documents, and print.
- **A sheet of paper** has one torn edge, at the bottom, and dots that thin out from the lower right corner. Documents, tables, buttons, and print have neither.
- **Corners are square.** macOS cuts the app icon's corners itself.
- **Lines are ink:** 2 px around a filled shape, 1.5 px around an empty one.
- **No effects:** no shadows, gradients, glows, or paper-grain filters.

## Type

IBM Plex sets everything typed.

- **Sans:** interface, buttons, tables, documents, and the titles of charts.
- **Mono:** figures, times, axis labels, and captions.
- **Serif:** headlines and long reading text, outside the app.
- **A large figure:** the number in mono, its unit in sans. In a line of data, both in mono.
- **Capitals:** table heads and labels are in sentence case.

Plex Sans and Plex Mono are in [`Resources/Fonts`](../../Resources/Fonts), each with its Open Font License. Plex Serif is on [IBM's site](https://www.ibm.com/plex/).

## Buttons

**One filled button to a screen.** It is yellow, or pink when the next thing is rest. On a yellow or pink ground the filled button is black.

<img src="../help/img/notice-rest.png" alt="The app's notice that rest is due, with a pink button for the break" width="480">

## Icons

The files are in [`icons`](icons). They draw in `currentColor`: paste the SVG into a page and the icon takes the color of the text around it.

| File | Means |
|---|---|
| `rest-empty.svg`, `rest-half.svg`, `rest-full.svg` | Rest. The cup fills as rest comes due |
| `rest-overdue.svg` | Rest overdue, with steam |
| `session.svg` | An AI session |
| `soft-stop.svg` | The end of the day, as a request |
| `hard-stop.svg` | The end of the day, with the screen locked |
| `timebox.svg` | An interval that ends on time |
| `interval.svg` | An interval that runs until you end it |
| `done.svg` | Done |

- **Drawing style:** one ink, a box of 12 to 14 units, lines of 1.4 to 1.6 units with round ends, and a solid shape where a line would be too fine. Only the cup has a color inside.
- **Beside a label:** on the middle of the capitals, and never in a circle or a badge.
- **Apple's symbols** stay in the app.

## In the app

The app takes what is fixed and starts from the defaults. Three things are its own:

- The black strip at the notch and the system font beside it.
- A day line that shows more kinds than the fills above.
- No sentence that explains a screen. Copy is labels, numbers, and button words.
