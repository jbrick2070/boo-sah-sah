# The Glass Orchid Protocol — six-minute film shot list

Times are elapsed from the start of the full film with the film camera active. From 1:30 to 3:44 the film is one unbroken take, and from 5:01 to 5:43 there is one more. Set changes happen while the orchid fills the frame. The flights are authored in `include/boo/film_flights.hpp`: speed and acceleration are continuous, the kite and homecoming flights bank into their turns, and unit tests check every flight against the shipped geometry. Madame N, the stage director, shifts the camera only between the flights.

Each flight withholds something and then shows it. That is the reason for every move in the table, and no two flights in a row use the same one.

| Time | Subject | Camera and action |
| --- | --- | --- |
| 0:00–0:32 | Last light | Skim the reflecting pool towards the setting sun as the silk banner catches the wind, turn upwind and crane up to the kites circling beside Taipei 101, and watch the city switch on. Full specification: `shot_spec_last_light.md`. |
| 0:32–0:45 | Rooftop sanctuary | Descend to flower height as the orchid opens and the enamel arches rise around it. |
| 0:45–0:48 | Glass Orchid | Settle in front of the open flower. The benchmark's 0:47 view. |
| 0:48–1:22 | The witness | Go in past the petal's edge to a dark mirror. At 1:00.5 a black shape crosses the rippled glass, too broken up to name (ray traced, or drawn by the mirror's own shader without rays). Turn round at 1:05: it was a night heron, and by 1:08 it is leaving. Back away between two mirrors until one of them hides the flower. |
| 1:22–1:30 | Shanghai river patrol | Cut to the bridge deck. Move forward past the near rail and pan partway with the police helicopter so its movement remains visible against the Bund. |
| 1:30–1:40 | Into the flower | Come out from behind the edge of a mirror and push in until the orchid's lip fills the frame. At 1:40 the woven canopy replaces the mirrors behind the glass. |
| 1:40–2:03 | Friend or trouble? | Sink down the stem until the flower has left the picture, and reach the lit water at 1:54. From 1:58 look up from underneath, where it towers. |
| 2:03–2:30 | Woven canopy | Climb over the woven arches with the flower half hidden, clear the crown at 2:23 and find it whole on its glowing pool, then dive back to the lip. The iris replaces the canopy at 2:30. |
| 2:30–2:47 | Madame N's iris | Back away as the iris opens around the flower and the stage lights come up, then slip past the edge of a petal towards the north parapet. |
| 2:47–3:02 | Courier delivery | Meet the drone in the air and circle the dock as the case comes down against the orchid. The planting cue fires at 2:55. |
| 3:02–3:15 | Sanctuary ecology | Carry on around the outside of the columns, with the planting in the foreground and the stage lights on the flower, and return to the lip. |
| 3:15–3:34 | Into the storm | Back out through the glass and into the turning strands. They close into a ring round the camera at 3:27. The low point is at 3:34. |
| 3:34–3:46 | Particle crown | Lift straight up through the ring from 3:40, until the whole terrace lies far below at 3:44. |
| 3:46–4:05 | Black kites over Taipei | Tip out of the crane into flight: over the rooftops, banking round into the afterglow, and finish on the wing among the kites. |
| 4:05–4:35 | Shenzhen Bay aircraft | Follow the banking eVTOL across its nose toward a starboard view. From 4:21.5 to 4:31.5, tilt up and tighten on the airborne refueling pair, then return to the landing pad for touchdown. |
| 4:35–4:55 | Over the wall | Come home low on the dark side of the building, with only the tops of the arches against the last light. Clear the edge at 4:42, slip past a mirror to the flower at 4:50, then go straight up to the stars. |
| 4:55–5:01 | Space station above Earth | Cut to the station and its solar arrays against Earth's curved horizon. A slight drift separates the station from the planet. |
| 5:01–5:19 | The light in the tower | One small gold light hangs inside Taipei 101, far away. Circle in until it is the tuned mass damper, at 5:15. |
| 5:19–5:35 | Down to the terrace | One move from the damper back to the flower, under the arches. The city stays lit until 5:34, and the moon climbs from its low city angle to the terrace's own. |
| 5:35–5:43 | The flower in the vase | Close in until the flower fills the frame. Some of the city's windows go dark one after another (5:34 to 5:37.4) while warm light runs down the petals' veins into the heart. At 5:38.5 (`kKeepsakeDoorway`) the terrace becomes the bathroom in a single frame and the camera changes scale with it, so the flower does not move. Pull back: it is a stem in a vase, and the flower's last light lies on the counter until the sun outshines it. |
| 5:43–6:00 | Dawn end card | Pull back to include the vanity, mirror and Taipei 101 window. Settle into a near-still title composition. |

## Pacing with the music

The film starts with *Neon Orchid* (about 135 BPM, first bar at 0:00.3) and moves on to *Acid Lotus* at 3:48 (132.5 BPM, first bar at 3:48.3). The flights' key moments sit on those bars, or on a beat where the bar is too far away. Cuts and set changes keep their own times.

| Moment | Film time | In the music |
| --- | --- | --- |
| Heron crosses the mirror | 1:00.46 | beat |
| Heron is leaving | 1:08.04 | bar |
| Through the glass to the canopy | 1:40 | the song drops to a hush, 0.1 s later |
| Down at the water | 1:54.35 | bar |
| Over the crown of the arch | 2:22.80 | bar, the song swells |
| Ring closes round the camera | 3:26.78 | bar, the song fills out |
| Lowest point in the storm | 3:33.89 | bar, new section |
| Over the wall | 4:42.47 | bar |
| At the flower | 4:49.71 | bar |
| The damper | 5:15.05 | bar, new phrase |
| The vase | 5:38.5 | 0.1 s before a bar where the song changes |

The song starts with the film and is not moved by a jump on the timeline, so this holds when the film plays from the start with its own songs. The built-in 120 BPM score and a viewer's own music are not matched.

With **Reduced Motion** on, none of the flights run and the film keeps its gentler camera and cuts. The orchid camera moves about ten degrees to either side of its opening angle. The tower camera covers about fifteen degrees. The parcel camera stays closer to the dock, the particle crane travels about one eighth of its full distance, and the space capsule appears already docked. Its camera cuts from the tower to the terrace at 5:31, and to the bathroom at 5:38.5. With CUDA off, the Particle Mutiny camera frames the GPU fallback ring.
