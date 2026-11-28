module excuse_test;

excuse { FILE_NOT_FOUND, INDEXING_FAILED, NO_VIDEO_TRACKS, NO_AUDIO_TRACKS, TRACK_LOADING_FAILED, FRAME_DECODING_FAILED, SET_OUTPUT_FORMAT_FAILED, }
bool is_initialized = false;

excuse { SHORT_ONE }
int x = 1;

<* Faults used by the demo. *>
excuse {
    <* The file was not found. *>
    NOT_FOUND,   // trailing comment
    BAD_INDEX @local,


    // standalone comment
    NO_TRACKS
}
faultset { A_ONE, B_TWO }

excuse A, B;
faultset C, D;
excuse LONG_FAULT_NAME_NUMBER_ONE, LONG_FAULT_NAME_NUMBER_TWO, LONG_FAULT_NAME_NUMBER_THREE, LONG_FAULT_NAME_NUMBER_FOUR;

<* Why nothing came back. *>
excuse GONE, LATE;

<* Doc before faultdef. *>
faultdef MISSING;
