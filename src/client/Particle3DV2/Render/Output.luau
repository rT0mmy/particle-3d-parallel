--!strict
--!native

-- Per-worker write batch. Filled in parallel, flushed once in the serial phase:
-- one BulkMoveTo for every CFrame, then the (LUT-quantized) over-lifetime property writes.
-- Arrays are reused across frames; only the stale tail is cleared so BulkMoveTo sees equal lengths.

export type Output = {
	mover: WorldRoot, -- BulkMoveTo target: Workspace, or the worker's WorldModel
	parts: { BasePart },
	cframes: { CFrame },
	n: number,
	flushedN: number,

	sizeParts: { BasePart },
	sizeValues: { Vector3 },
	sizeN: number,
	colorParts: { BasePart },
	colorValues: { Color3 },
	colorN: number,
	transparencyParts: { BasePart },
	transparencyValues: { number },
	transparencyN: number,
}

const MOVE_MODE = Enum.BulkMoveMode.FireCFrameChanged

const Output = {}

--[[
	Creates an empty write batch targeting Workspace.

	@return Output
--]]
function Output.new(): Output
	return {
		mover = workspace,
		parts = {},
		cframes = {},
		n = 0,
		flushedN = 0,

		sizeParts = {},
		sizeValues = {},
		sizeN = 0,
		colorParts = {},
		colorValues = {},
		colorN = 0,
		transparencyParts = {},
		transparencyValues = {},
		transparencyN = 0,
	}
end

--[[
	Clears the batch counters for a new frame (arrays are reused).

	@param o Output
--]]
function Output.reset(o: Output)
	o.n = 0
	o.sizeN = 0
	o.colorN = 0
	o.transparencyN = 0
end

--[[
	Whether this frame queued any CFrame or property writes.

	@param o Output
	@return boolean
--]]
function Output.hasWork(o: Output): boolean
	return o.n > 0 or o.sizeN > 0 or o.colorN > 0 or o.transparencyN > 0
end

--[[
	Serial only. Trims the stale tail, issues one BulkMoveTo for every queued CFrame, then the
	queued Size/Color/Transparency writes.

	@param o Output
--]]
function Output.flush(o: Output)
	local parts, cframes, n = o.parts, o.cframes, o.n
	for k = n + 1, o.flushedN do
		parts[k] = nil
		cframes[k] = nil
	end
	o.flushedN = n

	if n > 0 then
		debug.profilebegin("Particle3D.BulkMoveTo")
		o.mover:BulkMoveTo(parts, cframes, MOVE_MODE)
		debug.profileend()
	end

	if o.sizeN > 0 then
		debug.profilebegin("Particle3D.WriteSize")
		local sizeParts, sizeValues = o.sizeParts, o.sizeValues
		for k = 1, o.sizeN do
			sizeParts[k].Size = sizeValues[k]
		end
		debug.profileend()
	end

	if o.colorN > 0 then
		debug.profilebegin("Particle3D.WriteColor")
		local colorParts, colorValues = o.colorParts, o.colorValues
		for k = 1, o.colorN do
			colorParts[k].Color = colorValues[k]
		end
		debug.profileend()
	end

	if o.transparencyN > 0 then
		debug.profilebegin("Particle3D.WriteTransparency")
		local transparencyParts, transparencyValues = o.transparencyParts, o.transparencyValues
		for k = 1, o.transparencyN do
			transparencyParts[k].Transparency = transparencyValues[k]
		end
		debug.profileend()
	end
end

return Output
