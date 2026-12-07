--!strict
--!native

-- Camera basis + frustum tangents

const Config = require("../Config")

export type View = {
	cx: number,
	cy: number,
	cz: number,
	lx: number, -- look
	ly: number,
	lz: number,
	rx: number, -- right
	ry: number,
	rz: number,
	ux: number, -- up
	uy: number,
	uz: number,
	tanV: number,
	tanH: number,
	secV: number,
	secH: number,
	secD: number, -- secant of the frustum corner: any point in view has distance < depth * secD
	pixelScale: number, -- screen pixels per stud at depth 1
}

const View = {}

--[[
	Creates a view with neutral defaults.

	@return View
--]]
function View.new(): View
	return {
		cx = 0,
		cy = 0,
		cz = 0,
		lx = 0,
		ly = 0,
		lz = -1,
		rx = 1,
		ry = 0,
		rz = 0,
		ux = 0,
		uy = 1,
		uz = 0,
		tanV = 1,
		tanH = 1,
		secV = 1,
		secH = 1,
		secD = 1,
		pixelScale = 1,
	}
end

--[[
	Captures the current camera basis, frustum tangents and pixel scale.

	@param v View
--]]
function View.update(v: View)
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end

	local cf = camera.CFrame
	local p, look, right, up = cf.Position, cf.LookVector, cf.RightVector, cf.UpVector
	local viewport = camera.ViewportSize
	local aspect = if viewport.Y > 0 then viewport.X / viewport.Y else 1
	local tanV = math.tan(math.rad(camera.FieldOfView) * 0.5) * Config.FRUSTUM_MARGIN
	local tanH = tanV * aspect

	v.cx, v.cy, v.cz = p.X, p.Y, p.Z
	v.lx, v.ly, v.lz = look.X, look.Y, look.Z
	v.rx, v.ry, v.rz = right.X, right.Y, right.Z
	v.ux, v.uy, v.uz = up.X, up.Y, up.Z
	v.tanV, v.tanH = tanV, tanH
	v.secV, v.secH = math.sqrt(1 + tanV * tanV), math.sqrt(1 + tanH * tanH)
	v.secD = math.sqrt(1 + tanV * tanV + tanH * tanH)
	v.pixelScale = viewport.Y * 0.5 / (tanV / Config.FRUSTUM_MARGIN)
end

return View
