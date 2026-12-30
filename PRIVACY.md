# Star Privacy Policy

*Last updated: December 21, 2026*

Star ("the app") is a tool that removes airplane and satellite trails from nighttime timelapse image sequences. This policy explains what data the app accesses, how it is processed, and your rights under applicable privacy laws including the EU General Data Protection Regulation (GDPR).

## Summary

- **No telemetry or third-party tracking** — No analytics, crash reporters, advertising, or external SDKs.
- **Your data stays local** — Your images and results are read from and written to your own device. Star uploads none of them unless you choose to send a horizon submission or a help request (below).
- **Horizon submissions and help requests are opt-in** — Each one is sent only when you press Send. A help request becomes a public GitHub issue.
- **No accounts** — Star has no sign-in, and the developer receives nothing about you from the app beyond a horizon submission or help request you choose to send and what sending it involves.
- **Downloading a video from a link is opt-in** — Star contacts only the address you give it, and that server sees your IP address. Star sends it no images, files or personal data.
- **Processing is local** — All image processing happens on your device.

## Personal Data We Process

Star processes the following data on your device. It stays there, except what goes into a horizon submission you send.

### Image Files & Metadata
- The image sequences you open (which may contain identifiable individuals or places)
- Technical metadata read from the images: dimensions, bit depth, color space, capture timestamps, exposure settings, camera and lens model
- **Sensitive metadata**: GPS coordinates and location data, if embedded in your images

### User-Created Data
- App preferences and settings
- Processing configuration, outlier group decisions and per-frame results stored alongside your sequence
- Output images and videos you ask Star to create
- Horizon masks you paint, the automatic masks, and a record of what you did in the horizon painter, stored alongside your sequence
- Your choice about being asked to send horizon submissions
- After you press Send: a packaged copy of the submission and a record of its upload, in Star's application data folder. The copy is deleted once the submission is sent or cancelled. The records of finished and failed uploads, and any copy a failed upload left, are cleared when Star starts about 30 days later. An unfinished upload carries on the next time Star starts.

## Horizon Submissions (opt-in)

You can send a painted horizon to the developer to help improve automatic horizon detection. Star can offer this after you paint a horizon. You choose "Ask each time" or "Never", and can change that in Preferences. Nothing is sent unless you press Send for that submission.

### What is sent

- **Frames**: for a moving sequence, the painted frames you leave selected; for a stationary sequence, the frames you painted a horizon on and as many other frames of it as you choose in the dialog (at most 48 frames in all). Extra frames are sent only reduced unless you choose full resolution.
- **Masks**: your painted horizon masks, the automatic masks from before your edit when there are any, and a small picture of one frame with the mask's edge drawn on it.
- **What you did in the horizon painter**, for each painted frame where it was recorded: the area (band) you painted around the horizon, if you painted one; the first mask Star computed or showed you before any correction; the detection method; and the Star version.
- **Descriptions**: the name of the sequence's folder (also used as the scene name), the frames' file names and positions in the sequence, file checksums, the number of frames, image size, bit depth and format, the precision and tags you choose, for the set of frames and for single frames, the permission you agree to, the date and the Star version, and a random id.

**Metadata and what pictures show**: when Star detects GPS location data in a frame file, it removes it from the copy it sends. A file in which it detects none is sent unchanged. Other metadata (such as camera and lens model, serial numbers, exposure settings, capture time, names or place names) can therefore remain. The pictures themselves, and folder and file names, can also show people or places.

### Where it goes

Star sends the submission to a relay (a Cloudflare Worker). The relay stores it in a private GitHub repository of the developer, used as a staging area, and opens a review item there with the descriptions and the small picture. The developer then downloads the files to their own storage, reviews them and, if accepted, adds them to a horizon test collection. The relay sees your IP address; it stores only a salted hash of it, to limit how many submissions one address can send.

### Your permission

By sending a submission you agree to this: what you send **may be used to test and improve star; not published**. This covers keeping, copying, resizing and testing it for that purpose. You keep ownership of your images.

Your images and masks are not published. For an accepted submission, however, Star's public source code lists a description of it: its id, a neutral scene label (`upload-` and 12 characters computed from the sequence's folder name, not the name itself), whether the camera was stationary or moving, neutral frame positions and file names (`frame-0001.png` and so on; your folder and file names are replaced before the entry is written), file checksums, tags, precision, image format and bit depth, the detection method and Star version from the painter record, and test scores. The checksums and tags are the only parts of it that come from you directly: do not put a name or a place in a tag.

### Deleting a submission

After sending, Star shows the submission's id (with a "Copy ID" button). To have a submission deleted, send that id to the contact below. Email is recommended, because GitHub issues are public. The developer then removes the submitted files, test copies of them and test results made from them, the review item, and its entry in the public list. Earlier versions of that list remain in the public source history.

## Help Requests (opt-in)

Star's Help menu has "Get help with a problem…". It opens a dialog where you describe a problem. Nothing is sent until you press Send.

### What is sent

- **What you typed**: the summary (at most 120 characters) and the description (at most 20,000 characters). Do not put personal information in them.
- **System details**, only while "Include system details" is on (it is on by default): the dialog shows the exact `key: value` lines that will be sent. They are the Star version and which client sent the request (the Mac app or the desktop client), whether it is a debug or release build, the operating system name, version and architecture, whether Star runs translated, the processor model, its physical and logical core counts, the Mac's hardware model (macOS), the total memory, the free disk space of the volume Star is run from, the graphics device name and whether it is available and fully accelerated, whether the GPU merge is forced off, the language Star shows, the system locale, and (desktop client) the Java version and vendor. No entry is a file path, and your home folder and user name are replaced before anything is shown or sent. With the toggle off, no system details are sent.
- **Recent logs**, only while "Attach recent logs" is on (it is off by default; see below).
- Star sends no images, file names or folder names with a help request. The only files it can send are the logs you chose to attach. Those logs can include a report of how an earlier run ended, including a crash report with the signal and the last steps logged; it is cleaned like the rest of the log (see below).

### Attaching logs (opt-in)

Under the system details, "Attach recent logs" is off by default. When you turn it on, the dialog lists each log file that would be sent, with its size, and has a "Show in Finder" (Mac app) or "Open folder" (desktop client) button so you can read them first. With it off, no log is read or sent. If Star finds no logs, the option is disabled and says "No logs found".

- **Which files**: Star's own diagnostic logs from its log folder (`~/Library/Logs/star` on a Mac): the newest of each kind (the app and the engine) and the one before it, at most four files.
- **What is done to them on your computer, before anything is sent**: only the last 4 MB of each file is kept; your user name, your home folder, this computer's name and any email addresses are replaced with placeholders; and each file is compressed (gzip). Logs can still name sequences or settings you used. Read them first if that matters.
- **Where they go**: not into the public issue. They are stored as a draft release in a private GitHub repository (`star-horizon-test-data`), and the public issue only says how many logs were attached and links to that private place.
- **Who can see them**: only Star's maintainers, who have access to that repository. They are never posted publicly.
- **Deletion**: the relay deletes them after 90 days. To have them removed earlier, send the help request's issue number or link to the contact below and ask for the logs to be deleted.
- If some logs do not arrive, the issue is still opened and Star shows its link and which logs did not arrive.

### Where it goes

Star sends the request to the same relay as horizon submissions (a Cloudflare Worker). The relay opens a **public GitHub issue** in Star's public repository, labelled `user-help`, containing what is listed above except the logs, which are kept privately as described under "Attaching logs". **Anyone can read it**, and it stays public until the developer removes it. After sending, Star shows the issue's number and link. The relay sees your IP address; it keeps only a salted hash of it, to limit help requests to 5 a day from one address.

### Deleting a help request

To have a help request removed, send the issue's number or link to the contact below. Email is recommended. The developer then deletes the issue; GitHub may keep copies for a while, and anyone may already have copied it.

## Downloading a Video from a Link

If you choose "Load Video from URL…" and give Star an https link, Star downloads that file.

- Star contacts only the address you give it, and any address it redirects to.
- That server sees your IP address and Star's name and version (the request's User-Agent). Like any web server, it may log them.
- Star sends no images, files or personal data with the request.
- The downloaded file is saved in the folder you chose and is treated like any other source video.

## Network Access

Apart from a horizon submission or a help request you choose to send (to the relay described above, including the rest of an upload that did not finish, the next time Star starts), Star does not upload your images, metadata, or any other personal data. Apart from a video download from a link you give it (above), the only other network request the app makes is an anonymous check of GitHub's public releases page (`api.github.com`) to see whether a newer version of Star is available. This request carries no information about you, your images, or your settings, and is subject to GitHub's own privacy practices.

## How We Use Data

- **Processing**: Reading your images to detect and remove airplane and satellite trails and to build output sequences.
- **Persistence**: Saving your preferences and processing results locally so work can be resumed.
- **Horizon detection**: Using the submissions you send to test and improve Star, mainly its automatic horizon detection.

## Data Retention

- **Preferences and processing results**: Stored on your device until you delete them.
- **Output images and videos**: Written where you choose and kept until you delete them.
- **Temporary files**: The desktop client's engine keeps display copies of the open sequence's frames in its scratch folder (`.star-scratch` in your home folder). It deletes them when you close the sequence, or the next time Star starts if it stopped unexpectedly. Its logs folder there is kept (see the help section). Other intermediate files created while processing are cleaned up automatically.

Horizon submissions:

- **Unfinished uploads**: deleted from the relay and the staging repository after 24 hours (by an hourly cleanup; later if GitHub cannot be reached).
- **Relay records**: the hashed IP address counted against the sending limit is kept for about a day. The relay's record of a finished or cancelled submission, which includes that hash, is kept for about 30 days.
- **Staging files**: deleted from the GitHub repository once the developer has downloaded and checked them; until that succeeds they are kept, unless the submission is rejected.
- **Review item**: closed once the submission is accepted or rejected, but kept privately with the descriptions.
- **Rejected submissions**: the files are deleted; the id and the reason are logged.
- **Accepted submissions**: kept until you ask for deletion.

Help requests:

- **Help request logs**: attached logs are deleted after 90 days, or earlier on request.
- **Help requests**: the public issue stays until the developer removes it. The relay keeps the hashed IP address counted against the sending limit for about a day.

The developer retains no other data of yours, apart from what you send when you contact them.

## Legal Basis (GDPR)

Processing on your device is based on your own action of opening and processing your files; the developer receives none of that data and is not its controller or processor. For a horizon submission you send, the developer is the controller, and the processing is based on your consent. You can withdraw it at any time by asking for the submission to be deleted; use made of it before then is unaffected. The salted hash of your IP address is processed to prevent abuse of the relay (a legitimate interest).

## Your Rights

Under GDPR and similar privacy laws you have rights of access, correction, deletion, portability, and withdrawal of consent. For a horizon submission, contact us with its id to get a copy of it, correct its description, delete it (see "Deleting a submission") or withdraw your consent. You can also complain to your data protection authority.

The developer does not receive the data that stays on your device, so for that you exercise these rights directly:

- **Access / portability**: All data is in ordinary files on your device (images, JSON configuration and results).
- **Deletion**: Delete the files, or the app and its preferences, from your device.

For any question or request, contact us as described below.

## Security

Data on your device is protected by your device's own file system and OS-level access controls. Star transmits your images only as a horizon submission you choose to send; it is staged in a private repository and then kept on the developer's own storage.

## Third Parties

Star does not share your data with third parties, except as follows for a horizon submission you send: Cloudflare (the relay) and GitHub (the staging repository and review item) carry and store it under their own privacy practices; the developer works on horizon detection with AI coding assistants (Anthropic), which may be shown submitted frames, masks, overlay pictures and test results; and the description of an accepted submission is public, as set out above. Open-source libraries used for image processing run locally and do not receive your data outside your device. The release check described above contacts GitHub.

## Children's Privacy

Star does not knowingly collect personal information from children.

## Policy Changes

We may update this policy as Star evolves. The latest version is always available in this repository, with the date above updated.

## Contact & Requests

For privacy questions:
- Open an issue at https://github.com/brianm998/starry_timelapse_airplane_remover/issues
- Email: brian@preffect.com
