package gfx

import "core:time"
import "core:sys/windows"

Key_State :: enum { Held, Pressed, Released }

Key :: enum u8 {
	Mouse_Left = 0x01, Mouse_Right = 0x02, Mouse_Middle = 0x04,
	N0 = '0', N1 = '1', N2 = '2', N3 = '3', N4 = '4',
	N5 = '5', N6 = '6', N7 = '7', N8 = '8', N9 = '9',
	A = 'A', B = 'B', C = 'C', D = 'D', E = 'E', F = 'F', G = 'G', H = 'H', I = 'I',
	J = 'J', K = 'K', L = 'L', M = 'M', N = 'N', O = 'O', P = 'P', Q = 'Q', R = 'R',
	S = 'S', T = 'T', U = 'U', V = 'V', W = 'W', X = 'X', Y = 'Y', Z = 'Z',
	Tab = 0x09, Enter = 0x0D, Shift = 0x10, Ctrl = 0x11, Alt = 0x12, Esc = 0x1B, Space = 0x20,
	Left = 0x25, Up = 0x26, Right = 0x27, Down = 0x28,
}

window: struct {
	hwnd:            windows.HWND,
	mouse_pos:       Vec2,
	mouse_delta:     Vec2,
	mouse_scroll:    Vec2,
	mouse_locked:    bool,
	prev_time:       time.Tick,
	frame_time:      f32,
	resized:         bool,
	size:            [2]i32,
	key_state:       [256]bit_set[Key_State],
}

frame_time      :: proc()         -> f32  { return window.frame_time }
mouse_delta     :: proc()         -> Vec2 { return window.mouse_delta }
mouse_scroll    :: proc()         -> Vec2 { return window.mouse_scroll }
key_is_down     :: proc(key: Key) -> bool { return .Held     in window.key_state[key] }
key_is_pressed  :: proc(key: Key) -> bool { return .Pressed  in window.key_state[key] }
key_is_released :: proc(key: Key) -> bool { return .Released in window.key_state[key] }

init :: proc(title: cstring16) {
	hinstance := cast(windows.HINSTANCE)windows.GetModuleHandleW(nil)
	windows.RegisterClassW(&{
		lpfnWndProc   = window_proc,
		hInstance     = hinstance,
		hCursor       = windows.LoadCursorA(nil, windows.IDC_ARROW),
		hIcon         = windows.LoadIconW(hinstance, cast(windows.LPCWSTR)windows.MAKEINTRESOURCEW(1)),
		lpszClassName = "gfx_renderer",
	})

	window.hwnd = windows.CreateWindowExW(0, "gfx_renderer", title, windows.WS_OVERLAPPEDWINDOW | windows.WS_VISIBLE, windows.CW_USEDEFAULT, windows.CW_USEDEFAULT, windows.CW_USEDEFAULT, windows.CW_USEDEFAULT, nil, nil, hinstance, nil)
	windows.RegisterRawInputDevices(&{
		hwndTarget  = window.hwnd,
		usUsagePage = 0x01,
		usUsage     = 0x02,
	}, 1, size_of(windows.RAWINPUTDEVICE))

	audio_init()
	dx_init()
	window.prev_time = time.tick_now()
}

poll :: proc() {
	audio_update()
	for &state in window.key_state do state -= {.Pressed, .Released}
	window.mouse_delta  = {}
	window.mouse_scroll = {}

	msg: windows.MSG
	for windows.PeekMessageW(&msg, nil, 0, 0, windows.PM_REMOVE) {
		windows.TranslateMessage(&msg)
		windows.DispatchMessageW(&msg)
	}

	window.frame_time = cast(f32)time.duration_seconds(time.tick_lap_time(&window.prev_time))
	if window.mouse_locked {
		pt := windows.POINT{window.size.x / 2, window.size.y / 2}
		windows.ClientToScreen(window.hwnd, &pt)
		windows.SetCursorPos(pt.x, pt.y)
		window.mouse_pos = Vec2(window.size) / 2
	}
}

set_mouse_locked :: proc "contextless" (locked: bool) {
	if window.mouse_locked == locked do return
	window.mouse_locked = locked

	if locked {
		rect: windows.RECT
		windows.GetClientRect(window.hwnd, &rect)
		tl := windows.POINT{rect.left, rect.top}
		br := windows.POINT{rect.right, rect.bottom}
		windows.ClientToScreen(window.hwnd, &tl)
		windows.ClientToScreen(window.hwnd, &br)
		windows.ClipCursor(&{tl.x, tl.y, br.x, br.y})
		windows.ShowCursor(windows.FALSE)
	} else {
		windows.ClipCursor(nil)
		windows.ShowCursor(windows.TRUE)
	}
}

button_update :: proc "contextless" (button: Key, down: bool) {
	if .Held in window.key_state[button] == down do return
	if down {
		window.key_state[button] += {.Held, .Pressed}
	} else {
		window.key_state[button] -= {.Held}
		window.key_state[button] += {.Released}
	}
}

window_proc :: proc "system" (hwnd: windows.HWND, msg: windows.UINT, wparam: windows.WPARAM, lparam: windows.LPARAM) -> windows.LRESULT {
	switch msg {
	case windows.WM_CLOSE, windows.WM_DESTROY:
		windows.ExitProcess(0)
	case windows.WM_SIZE:
		window.size = {i32(windows.LOWORD(lparam)), i32(windows.HIWORD(lparam))}
		window.resized = true
	case windows.WM_KILLFOCUS:
		for k in Key do button_update(k, false)
		set_mouse_locked(false)
		windows.ReleaseCapture()
	case windows.WM_LBUTTONDOWN:
		button_update(.Mouse_Left, true)
		windows.SetCapture(hwnd)
	case windows.WM_LBUTTONUP:
		button_update(.Mouse_Left, false)
		windows.ReleaseCapture()
	case windows.WM_MBUTTONDOWN:
		button_update(.Mouse_Middle, true)
		windows.SetCapture(hwnd)
	case windows.WM_MBUTTONUP:
		button_update(.Mouse_Middle, false)
		windows.ReleaseCapture()
	case windows.WM_RBUTTONDOWN:
		button_update(.Mouse_Right, true)
		windows.SetCapture(hwnd)
	case windows.WM_RBUTTONUP:
		button_update(.Mouse_Right, false)
		windows.ReleaseCapture()
	case windows.WM_MOUSEMOVE:
		window.mouse_pos = {f32(windows.GET_X_LPARAM(lparam)), f32(windows.GET_Y_LPARAM(lparam))}
	case windows.WM_INPUT:
		raw: windows.RAWINPUT
		size := u32(size_of(raw))
		if windows.GetRawInputData(cast(windows.HRAWINPUT)lparam, windows.RID_INPUT, &raw, &size, size_of(windows.RAWINPUTHEADER)) != ~windows.UINT(0) {
			if raw.header.dwType == windows.RIM_TYPEMOUSE && (raw.data.mouse.usFlags & windows.MOUSE_MOVE_ABSOLUTE) == 0 {
				window.mouse_delta.x += f32(raw.data.mouse.lLastX)
				window.mouse_delta.y += f32(raw.data.mouse.lLastY)
			}
		}
	case windows.WM_MOUSEHWHEEL:
		window.mouse_scroll.x += f32(windows.GET_WHEEL_DELTA_WPARAM(wparam)) / windows.WHEEL_DELTA
	case windows.WM_MOUSEWHEEL:
		window.mouse_scroll.y += f32(windows.GET_WHEEL_DELTA_WPARAM(wparam)) / windows.WHEEL_DELTA
	case windows.WM_SYSKEYDOWN, windows.WM_SYSKEYUP, windows.WM_KEYDOWN, windows.WM_KEYUP:
		button_update(cast(Key)wparam, (lparam & (1 << 31)) == 0)
	}
	return windows.DefWindowProcW(hwnd, msg, wparam, lparam)
}