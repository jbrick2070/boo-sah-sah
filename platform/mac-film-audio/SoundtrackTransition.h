#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN
// Builds only the 16 ms sample overlap. Call off the real-time render thread.
// The returned buffer is not wired into SoundtrackPlayer yet.
AVAudioPCMBuffer * _Nullable BooPrepareAlbumTransition(NSURL *oldTrack, NSURL *newTrack, NSError **error);
AVAudioPCMBuffer * _Nullable BooPrepareTrackTransition(NSURL *oldTrack, uint64_t oldStart, NSURL *newTrack, NSError **error);
AVAudioPCMBuffer * _Nullable BooPrepareTrackTransitionWithFiles(AVAudioFile *oldTrack, uint64_t oldStart, AVAudioFile *newTrack, NSError **error);
// Builds a bounded range with the original 50 ms track seam envelope.
AVAudioPCMBuffer * _Nullable BooPrepareSeamRange(NSURL *track, uint64_t start, AVAudioFrameCount count, NSError **error);
NS_ASSUME_NONNULL_END
