package gfx

import "core:sys/windows"
import "vendor:windows/wasapi"

SAMPLE_RATE :: 48000

audio: struct {
	audio_client:  ^wasapi.IAudioClient,
	render_client: ^wasapi.IAudioRenderClient,
	ring:          [SAMPLE_RATE * 5][2]f32,
	pos:           u32,
	volume:        f32,
	buffer_size:   u32,
}

audio_init :: proc() {
	windows.CoInitializeEx(nil, .MULTITHREADED)

	enumerator: ^wasapi.IMMDeviceEnumerator
	windows.CoCreateInstance(wasapi.CLSID_MMDeviceEnumerator, nil, windows.CLSCTX_INPROC_SERVER, wasapi.IID_IMMDeviceEnumerator, cast(^rawptr)&enumerator)

	device: ^wasapi.IMMDevice
	enumerator->GetDefaultAudioEndpoint(.Render, .Console, &device)
	device->Activate(wasapi.IID_IAudioClient, windows.CLSCTX_INPROC_SERVER, nil, cast(^rawptr)&audio.audio_client)

	format := wasapi.WAVEFORMATEX{
		wFormatTag      = .IEEE_FLOAT,
		nChannels       = 2,
		nSamplesPerSec  = SAMPLE_RATE,
		nAvgBytesPerSec = 8 * SAMPLE_RATE,
		nBlockAlign     = 8,
		wBitsPerSample  = 32,
	}

	audio.audio_client->Initialize(.SHARED, 0x88000000, 500000, 0, &format, nil)
	audio.audio_client->GetService(wasapi.IID_IAudioRenderClient, cast(^rawptr)&audio.render_client)
	audio.audio_client->GetBufferSize(&audio.buffer_size)
	audio.audio_client->Start()
	audio.volume = 1.0
}

audio_play :: proc(sound: [][2]f32, volume: f32 = 1.0) {
	for s, i in sound {
		index := (audio.pos + u32(i)) % len(audio.ring)
		audio.ring[index] += s * volume
	}
}

audio_update :: proc() {
	padding: u32
	audio.audio_client->GetCurrentPadding(&padding)

	n := audio.buffer_size - padding
	if n == 0 do return

	buffer: [^][2]f32
	audio.render_client->GetBuffer(n, cast(^[^]u8)&buffer)

	for i in 0 ..< n {
		index := (audio.pos + i) % len(audio.ring)
		buffer[i] = audio.ring[index] * audio.volume
		audio.ring[index] = {0, 0}
	}

	audio.pos += n
	audio.render_client->ReleaseBuffer(n, 0)
}