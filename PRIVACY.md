# Star Privacy Policy

*Last updated: December 2026*

Star ("the app") is a tool that removes airplane and satellite trails from nighttime timelapse image sequences. This policy explains what data the app accesses, how it is processed, and your rights under applicable privacy laws including the EU General Data Protection Regulation (GDPR).

## Summary

- **No telemetry or third-party tracking** — No analytics, crash reporters, advertising, or external SDKs.
- **Your data stays local** — Your images and results are read from and written to your own device. Star uploads none of them unless you choose to send a horizon submission (below).
- **No accounts** — Star has no sign-in, and the developer collects nothing about you beyond what you choose to send.
- **Fully transparent** — All processing happens on your device.

## Personal Data We Process

Star processes the following data, entirely on your device:

### Image Files & Metadata
- The image sequences you open (which may contain identifiable individuals or places)
- Technical metadata read from the images: dimensions, bit depth, color space, capture timestamps, exposure settings, camera and lens model
- **Sensitive metadata**: GPS coordinates and location data, if embedded in your images

### User-Created Data
- App preferences and settings
- Processing configuration, outlier group decisions and per-frame results stored alongside your sequence
- Output images and videos you ask Star to create

## Horizon Submissions (opt-in)

You can send a painted horizon to the developer to help improve automatic horizon detection. Nothing is sent unless you agree to send that submission. A submission contains:

- **Frames**: the frames you painted a horizon on, any extra frames from the same sequence you choose to add, and reduced-size copies. Location metadata is removed; other metadata in a frame file (such as camera model, exposure settings and capture time) can remain.
- **Masks**: your corrected horizon masks, the automatic masks from before your edit when there are any, and a small picture of one frame with the mask's edge drawn on it.
- **What you did in the horizon painter**, for each painted frame where it was recorded: the area (band) you painted around the horizon, if you painted one; the first mask Star computed or showed you before any correction; the detection method; and the Star version.
- **Descriptions**: the sequence's name and frame file names, number of frames, image size and format, the scene name, precision, tags and notes you give, the licence you agree to, the date and the Star version, and a random id for the submission.

Submissions go through a relay (a Cloudflare Worker) to a private GitHub repository of the developer, which opens a review item there. The relay keeps a salted hash of your IP address to limit how many submissions one address can send. Accepted submissions are kept in the developer's horizon test collection. To have a submission deleted, contact us with its id.

## Network Access

Apart from a horizon submission you choose to send, Star does not upload your images, metadata, or any other personal data. The only other network request the app makes is an anonymous check of GitHub's public releases page (`api.github.com`) to see whether a newer version of Star is available. This request carries no information about you, your images, or your settings, and is subject to GitHub's own privacy practices.

## How We Use Data

- **Processing**: Reading your images to detect and remove airplane and satellite trails and to build output sequences.
- **Persistence**: Saving your preferences and processing results locally so work can be resumed.
- **Horizon detection**: Using the submissions you send to test and improve it.

## Data Retention

- **Preferences and processing results**: Stored on your device until you delete them.
- **Output images and videos**: Written where you choose and kept until you delete them.
- **Temporary files**: Intermediate files created while processing are cleaned up automatically.

- **Horizon submissions**: Kept by the developer until you ask for deletion, or deleted when rejected at review.

The developer retains no other data of yours.

## Legal Basis (GDPR)

Processing on your device is based on your own action of opening and processing your files; the developer receives none of that data and is not its controller or processor. For a horizon submission you send, the developer is the controller, and the processing is based on your consent, which you can withdraw by asking for the submission to be deleted.

## Your Rights

Under GDPR and similar privacy laws you have rights of access, deletion, portability, and withdrawal of consent. For a horizon submission, contact us with its id. The developer holds none of your other data, so for that you exercise these directly:

- **Access / portability**: All data is in ordinary files on your device (images, JSON configuration and results).
- **Deletion**: Delete the files, or the app and its preferences, from your device.

For any question or request, contact us as described below.

## Security

Your data is protected by your device's own file system and OS-level access controls. Star transmits it only as a horizon submission you choose to send, which is stored in a private repository.

## Third Parties

Star does not share your data with third parties, other than the services that carry and store a horizon submission you send (Cloudflare and GitHub). Open-source libraries used for image processing run locally and do not receive your data outside your device. The release check described above contacts GitHub.

## Children's Privacy

Star does not knowingly collect personal information from children.

## Policy Changes

We may update this policy as Star evolves. The latest version is always available in this repository, with the date above updated.

## Contact & Requests

For privacy questions:
- Open an issue at https://github.com/brianm998/starry_timelapse_airplane_remover/issues
- Email: brian@preffect.com
