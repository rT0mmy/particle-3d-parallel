--!native
--!strict

local Frustum = {}

export type FrustumPlane = {[number]: Vector3|number}

@native @checked local function distancePlaneFromOrigin(planePoint: Vector3, normal: Vector3): number
	return -normal:Dot(planePoint)
end

@native @checked function Frustum:GetIntersectionPlanes(cframe: CFrame, fov: number, maxAxisFov: number, maxDistance: number): {[number]: FrustumPlane}
	local cameraHorizontalLimit = math.rad(maxAxisFov) * 0.5
	local cameraverticalLimit = math.rad(fov) * 0.5

	local near, far, right, left, bottom, top = 
		(cframe),
		(cframe * CFrame.new(0, 0, -maxDistance)),
		cframe * CFrame.Angles(0, -cameraHorizontalLimit, 0),
		cframe * CFrame.Angles(0, cameraHorizontalLimit, 0), 
		cframe * CFrame.Angles(-cameraverticalLimit, 0, 0),
		cframe * CFrame.Angles(cameraverticalLimit, 0, 0)
	
	return {
			{near.LookVector, distancePlaneFromOrigin(near.Position, near.LookVector)},
			{-far.LookVector, distancePlaneFromOrigin(far.Position, -far.LookVector)},
			{-right.RightVector, distancePlaneFromOrigin(right.Position, -right.RightVector)},
			{left.RightVector, distancePlaneFromOrigin(left.Position, left.RightVector)},
			{bottom.UpVector, distancePlaneFromOrigin(bottom.Position, bottom.UpVector)},
			{-top.UpVector, distancePlaneFromOrigin(top.Position, -top.UpVector)}
	}
end

@native @checked function Frustum:IntersectCheck(planes: {[number]: FrustumPlane}, pos: Vector3, absSize: number): boolean
	for _, plane in planes do
		if (pos:Dot(plane[1])) + plane[2] + absSize * 0.7 <= 0 then
			return false
		end
	end
	
	return true
end

return Frustum