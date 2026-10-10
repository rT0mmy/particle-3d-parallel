--!strict
--!native

local InstancePool = {}
InstancePool.DefaultPoolSize = 0x100

export type InstancePool<T> = {
	Size: number,
	GetPointer: number,
	ReturnPointer: number,
	AvailableCount: number,
	
	Instances: {[number]: T},
	
	GetInstance: (self: InstancePool<T>) -> T,
	ReturnInstance: (self: InstancePool<T>, T) -> nil,
	ForceReturnAll: (self: InstancePool<T>) -> nil,
	Destroy: (self: InstancePool<T>) -> nil,
}

function InstancePool.new<T>(instanceTemplate: T  & Instance, poolSize: number): InstancePool<T>
	poolSize = poolSize or InstancePool.DefaultPoolSize
	
	local pool = {
		Size = poolSize,
		GetPointer = 1,
		ReturnPointer = 1,
		AvailableCount = poolSize,
		
		Instances = table.create(poolSize),
		
		GetInstance = InstancePool.GetInstance,
		ReturnInstance = InstancePool.ReturnInstance,
		ForceReturnAll = InstancePool.ForceReturnAll,
		Destroy = InstancePool.Destroy
	}

	for _ = 1, pool.Size do
		table.insert(pool.Instances, instanceTemplate:Clone())
	end
	
	return pool
end

function InstancePool.GetInstance<T>(self: InstancePool<T>)
	if self.AvailableCount <= 0 then
		return nil --warn("[instance_pool]: Pool is exhausted, consider increasing the pool size")
	end

	local instance = self.Instances[self.GetPointer]

	self.GetPointer = self.GetPointer + 1
	if self.GetPointer > self.Size then
		self.GetPointer = 1
	end

	self.AvailableCount = self.AvailableCount - 1

	return instance
end

function InstancePool.ReturnInstance<T>(self: InstancePool<T>, instance): nil
	if not instance then
		return nil --warn("[instance_pool]: Instance cannot be nil")
	end

	self.Instances[self.ReturnPointer] = instance

	self.ReturnPointer = self.ReturnPointer + 1
	if self.ReturnPointer > self.Size then
		self.ReturnPointer = 1
	end

	self.AvailableCount = self.AvailableCount + 1

	return nil
end

function InstancePool.ForceReturnAll<T>(self: InstancePool<T>): nil
	self.GetPointer = 1
	self.ReturnPointer = 1
	self.AvailableCount = self.Size

	for i = 1, self.Size do
		local instance = self.Instances[i]
		--instance.Parent = nil
	end
	
	return nil
end

function InstancePool.Destroy<T>(self: InstancePool<T & Instance>): nil
	for i, v in self.Instances do
		v:Destroy()
	end
	
	self:ForceReturnAll()
	
	
	return nil
end

return InstancePool