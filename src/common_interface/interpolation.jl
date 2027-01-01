# Use the stored values and slopes at one additional point to raise the degree of the
# Hermite interpolant from three to five. Native dense output is available only on the
# current step. This needs no extra stored states or right-hand side evaluations.
struct HermiteGrid{T, I} <: AbstractVector{T}
    # Retain the ordinary interpolant for interval search, indexing, non-dense solves
    # and sensitivity mode. Both interpolants share the same t, u and du storage.
    base::I
    extend::Bool
end
Base.size(grid::HermiteGrid) = size(grid.base.t)
Base.getindex(grid::HermiteGrid, i::Int) = grid.base.t[i]
Base.IndexStyle(::Type{<:HermiteGrid}) = IndexLinear()

const SundialsInterpolation = SciMLBase.BasicInterpolation{T, U, D} where {T <: HermiteGrid, U, D}

# Never span an event or reconstruct from a user-specified output grid. Make the
# decision at run time, so changing save options preserves the solution type.
function ode_interpolation(alg, t, u, du, dense, regular)
    base = SciMLBase.BasicInterpolation(t, u, du, dense)
    high_order = if alg isa CVODE_Adams
        alg.max_order > 4
    elseif alg isa ARKODE && alg.stiffness == Explicit() && alg.etable === nothing
        alg.order > 4
    else
        return base
    end
    grid = HermiteGrid{eltype(t), typeof(base)}(base, regular && high_order)
    return SciMLBase.BasicInterpolation(grid, u, du, dense)
end

function SciMLBase.interp_summary(id::SundialsInterpolation)
    return id.dense && id.t.extend ? "5th order Hermite" : SciMLBase.interp_summary(id.t.base)
end

# Add w(θ) q(θ) to the cubic with w(θ) = θ²(θ-1)². This leaves both end
# values and slopes unchanged. The linear q makes the polynomial match the
# value and slope at the third point x as well. Compute its weights once for
# all components, including the chain rule for time derivatives.
@inline function quintic_weights(θ, h, x, ::Val{D}) where {D}
    r = θ * (θ - 1)
    w = r^2
    dw = 2 * r * (2 * θ - 1)
    ddw = 12 * r + 2
    # The Dth derivative of w*q is A*q(θ) + B*q'(θ).
    A, B = if D == 0
        w, zero(w)
    elseif D == 1
        dw, w
    elseif D == 2
        ddw, 2 * dw
    else
        12 * (2 * θ - 1), 3 * ddw
    end
    # a and b multiply the value and slope residuals of the cubic at x.
    scale = inv((x * (x - 1))^2 * h^D)
    b = ((θ - x) * A + B) * scale
    a = A * scale - 2 * (2 * x - 1) * b / (x * (x - 1))
    c = x * (a * x * (2 * x - 3) + 6 * b * (x - 1))
    d = -h * (x - 1) * (a * x * (x - 1) + b * (3 * x - 1))
    e = -h * x * (a * x * (x - 1) + b * (3 * x - 2))
    return a, b * h, c, d, e
end

@inline function quintic_term(weights, y0, y1, dy0, dy1, z, dz)
    a, b, c, d, e = weights
    return a * (z - y0) + b * dz + c * (y1 - y0) + d * dy0 + e * dy1
end

select_components(a, ::Nothing) = a
select_components(a, idxs::Number) = a[idxs]
select_components(a, idxs) = view(a, idxs)

function add_correction!(val, id::SundialsInterpolation, tval, idxs, deriv::Val{D}, inplace = false) where {D}
    (; t, u, du) = id.t.base
    length(t) >= 3 && length(du) == length(t) || return val
    i = max(2, searchsortedfirst(t, tval; rev = t[end] < t[1]))
    i <= length(t) || return val
    # The base interpolant can return a saved state by reference at a knot.
    D <= 1 && (tval == t[i] || tval == t[i - 1]) && return val
    h = t[i] - t[i - 1]
    iszero(h) && return val
    # Prefer the preceding step. Avoid ill-conditioned fits on disparate steps.
    left = i > 2 ? (t[i - 1] - t[i - 2]) / h : zero(h)
    right = i < length(t) ? (t[i + 1] - t[i]) / h : zero(h)
    j = if 1 / 2 <= left <= 2
        i - 2
    elseif 1 / 2 <= right <= 2
        i + 1
    else
        return val
    end
    θ = (tval - t[i - 1]) / h
    x = (t[j] - t[i - 1]) / h
    y0 = select_components(u[i - 1], idxs)
    y1 = select_components(u[i], idxs)
    dy0 = select_components(du[i - 1], idxs)
    dy1 = select_components(du[i], idxs)
    z = select_components(u[j], idxs)
    dz = select_components(du[j], idxs)
    weights = quintic_weights(θ, h, x, deriv)
    if val isa StridedArray && y0 isa StridedArray
        @inbounds @simd for k in eachindex(val, y0, y1, dy0, dy1, z, dz)
            val[k] += quintic_term(weights, y0[k], y1[k], dy0[k], dy1[k], z[k], dz[k])
        end
        return val
    elseif inplace || ismutable(val)
        val .+= quintic_term.(Ref(weights), y0, y1, dy0, dy1, z, dz)
        return val
    else
        return val .+ quintic_term.(Ref(weights), y0, y1, dy0, dy1, z, dz)
    end
end

function base_interpolation(id::SundialsInterpolation)
    base = id.t.base
    return id.sensitivitymode ? SciMLBase.enable_interpolation_sensitivitymode(base) : base
end

function (id::SundialsInterpolation)(
        tvals, idxs, deriv, p, continuity::Symbol = :left
    )
    base = base_interpolation(id)
    val = base(tvals, idxs, deriv, p, continuity)
    id.dense && id.t.extend || return val
    tvals isa Number && return add_correction!(val, id, tvals, idxs, deriv())
    for j in eachindex(tvals)
        val.u[j] = add_correction!(val.u[j], id, tvals[j], idxs, deriv())
    end
    return val
end

function (id::SundialsInterpolation)(
        out, tvals, idxs, deriv, p, continuity::Symbol = :left
    )
    base = base_interpolation(id)
    ret = base(out, tvals, idxs, deriv, p, continuity)
    id.dense && id.t.extend || return ret
    if tvals isa Number
        add_correction!(out, id, tvals, idxs, deriv(), true)
    else
        for j in eachindex(tvals)
            out[j] = add_correction!(out[j], id, tvals[j], idxs, deriv())
        end
    end
    return ret
end
